import Foundation
import CryptoKit
import Darwin

/// Shared by the adapters during the menu bar app's initial history read.
final class StartupLogScanPacer: @unchecked Sendable {
    @TaskLocal static var current: StartupLogScanPacer?
    private let lock = NSLock()
    private var workStartedAt = DispatchTime.now().uptimeNanoseconds

    func checkpoint() {
        lock.withLock {
            guard DispatchTime.now().uptimeNanoseconds - workStartedAt >= 80_000_000 else { return }
            // Allow the CPU to rest between batches on the background worker.
            Thread.sleep(forTimeInterval: 0.015)
            workStartedAt = DispatchTime.now().uptimeNanoseconds
        }
    }
}

enum JSONLLineFilter {
    static func matches(_ data: Data, any markers: [StaticString]) -> Bool {
        data.withUnsafeBytes { matches($0.baseAddress, count: $0.count, any: markers) }
    }

    static func matches(_ start: UnsafeRawPointer?, count: Int, any markers: [StaticString]) -> Bool {
        if markers.isEmpty { return true }
        guard let start, count > 0 else { return false }
        return markers.contains { memmem(start, count, $0.utf8Start, $0.utf8CodeUnitCount) != nil }
    }
}

/// One cache per source. Commits complete lines and previews an unfinished final
/// line on a copy, so a valid JSON object without LF is visible without duplication.
final class IncrementalJSONL<State: Sendable>: @unchecked Sendable {
    struct Result {
        let state: State
        let readSucceeded: Bool
    }
    private struct Stamp: Equatable {
        let inode: UInt64
        let device: UInt64
        let size: UInt64
        let modified: Date
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int
        init(_ url: URL) throws {
            var metadata = stat()
            try url.withUnsafeFileSystemRepresentation { path in
                guard let path, stat(path, &metadata) == 0,
                      metadata.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            }
            inode = metadata.st_ino
            device = UInt64(UInt32(bitPattern: metadata.st_dev))
            size = UInt64(metadata.st_size)
            modifiedNanos = metadata.st_mtimespec.tv_nsec
            modified = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec) + Double(modifiedNanos) / 1e9)
            changedSeconds = metadata.st_ctimespec.tv_sec
            changedNanos = metadata.st_ctimespec.tv_nsec
        }
        func sameFile(_ other: Self) -> Bool { inode == other.inode && device == other.device }
    }
    private struct Entry {
        var stamp: Stamp
        var committed: State
        var preview: State
        var tail: Data
        var lines: Int
        var digest: SHA256.Digest
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var probedFiles: [(url: URL, stamp: Stamp)] = []
    private var generation: UInt64 = 0
    private(set) var maximumReadSize = 0
    private(set) var bytesRead: UInt64 = 0 // Internal diagnostics; never contains log content.
    var revision: UInt64 { lock.withLock { generation } }

    func retainOnly(_ paths: Set<String>, probingRecentFiles limit: Int = 0) {
        lock.withLock {
            let removed = entries.keys.filter { !paths.contains($0) }
            if !removed.isEmpty { generation &+= 1 }
            for path in removed { entries.removeValue(forKey: path) }
            probedFiles = limit > 0 ? entries.sorted { $0.value.stamp.modified > $1.value.stamp.modified }
                .prefix(limit).map { (URL(fileURLWithPath: $0.key), $0.value.stamp) } : []
        }
    }

    /// Compare against the bytes actually consumed, including when the writer
    /// appended again before that read finished. Never wait on an active parser.
    func hasProbedChanges() -> Bool {
        guard lock.try() else { return false }
        let files = probedFiles
        lock.unlock()
        return files.contains { (try? Stamp($0.url)) != $0.stamp }
    }

    func read(at url: URL, initial: State, matchingAny markers: [StaticString] = [],
              consume: (inout State, Data, Int, Date) -> Void) -> Result {
        lock.withLock {
            let key = url.path
            do {
                let stamp = try Stamp(url)
                if let old = entries[key], old.stamp == stamp {
                    return Result(state: old.preview, readSucceeded: true)
                }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                func read(_ offset: UInt64, _ count: Int) throws -> Data {
                    try handle.seek(toOffset: offset)
                    let data = try handle.read(upToCount: count) ?? Data()
                    bytesRead += UInt64(data.count)
                    maximumReadSize = max(maximumReadSize, data.count)
                    return data
                }
                let chunkSize = 256 * 1024
                var previous: Entry?
                var digest = SHA256()
                if let old = entries[key], stamp.sameFile(old.stamp), stamp.size > old.stamp.size {
                    // A larger file can also have been rewritten in place. Hash the
                    // existing prefix before reusing its cumulative parser state.
                    // Use larger reads for verification, where there is no JSON
                    // decoding or temporary line storage to keep bounded per chunk.
                    let validationSize = Int(min(old.stamp.size, 768 * 1024))
                    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: validationSize, alignment: 16)
                    defer { buffer.deallocate() }
                    var offset: UInt64 = 0
                    while offset < old.stamp.size {
                        let length = Int(min(UInt64(validationSize), old.stamp.size - offset))
                        let count = pread(handle.fileDescriptor, buffer.baseAddress!, length, off_t(offset))
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw CocoaError(.fileReadUnknown) }
                        bytesRead += UInt64(count)
                        maximumReadSize = max(maximumReadSize, count)
                        digest.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: count))
                        offset += UInt64(count)
                    }
                    if digest.finalize() == old.digest { previous = old }
                    else { digest = SHA256() }
                }
                let offset = previous?.stamp.size ?? 0
                var state = previous?.committed ?? initial
                var lines = previous?.lines ?? 0
                var pending = previous?.tail ?? Data()
                let boundarySize = Int(min(128, stamp.size))
                let suffixOffset = stamp.size - UInt64(boundarySize)
                let prefix = try read(0, boundarySize)
                let suffix = try read(suffixOffset, boundarySize)
                guard prefix.count == boundarySize, suffix.count == boundarySize else { throw CocoaError(.fileReadUnknown) }
                var position = offset
                let startupPacer = StartupLogScanPacer.current
                // Bound temporary allocations during the initial scan too. Reading a
                // whole large file through FileHandle leaves a large reusable malloc
                // buffer in a long-lived menu bar process even after it is freed.
                while position < stamp.size {
                    let count = Int(min(UInt64(chunkSize), stamp.size - position))
                    try autoreleasepool {
                        let chunk = try read(position, count)
                        guard chunk.count == count else { throw CocoaError(.fileReadUnknown) }
                        digest.update(data: chunk)
                        chunk.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                            guard let base = buffer.baseAddress else { return }
                            var start = base
                            let end = base + buffer.count
                            while start < end, let newline = memchr(start, 0x0A, end - start) {
                                let count = UnsafeRawPointer(newline) - start
                                lines += 1
                                if pending.isEmpty {
                                    if JSONLLineFilter.matches(start, count: count, any: markers) {
                                        consume(&state, Data(bytes: start, count: count), lines, stamp.modified)
                                    }
                                } else {
                                    pending.append(start.assumingMemoryBound(to: UInt8.self), count: count)
                                    if JSONLLineFilter.matches(pending, any: markers) {
                                        consume(&state, pending, lines, stamp.modified)
                                    }
                                    pending = Data()
                                }
                                start = UnsafeRawPointer(newline) + 1
                            }
                            // A long line may span several chunks. Only visit each
                            // chunk's new bytes while looking for its terminator.
                            if start < end {
                                pending.append(start.assumingMemoryBound(to: UInt8.self), count: end - start)
                            }
                        }
                    }
                    position += UInt64(count)
                    startupPacer?.checkpoint()
                }
                let tail = pending
                var preview = state
                autoreleasepool {
                    if !tail.isEmpty && JSONLLineFilter.matches(tail, any: markers) {
                        consume(&preview, tail, lines + 1, stamp.modified)
                    }
                }
                let finalStamp = try Stamp(url)
                if finalStamp != stamp {
                    // An active writer can append while we parse the original
                    // length. Keep that prefix and leave the new bytes for the
                    // next scan, provided the identity and boundaries agree.
                    guard finalStamp.sameFile(stamp), finalStamp.size > stamp.size,
                          try read(0, boundarySize) == prefix, try read(suffixOffset, boundarySize) == suffix
                    else { throw CocoaError(.fileReadUnknown) }
                }
                entries[key] = Entry(stamp: stamp, committed: state, preview: preview, tail: tail,
                    lines: lines, digest: digest.finalize())
                generation &+= 1
                return Result(state: preview, readSucceeded: true)
            } catch {
                if entries.removeValue(forKey: key) != nil { generation &+= 1 }
                return Result(state: initial, readSucceeded: false)
            }
        }
    }
}
