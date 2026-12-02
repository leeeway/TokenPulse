using Microsoft.Win32.SafeHandles;
using System.Runtime.InteropServices;

namespace TokenPulse.Core;

internal static class WindowsFileMetadata
{
    internal readonly record struct Identity(ulong Volume, ulong Low, ulong High);
    internal readonly record struct Times(long LastWrite, long Change);

    public static Identity? GetIdentity(SafeFileHandle file)
    {
        const int fileIdInfo = 18;
        if (!OperatingSystem.IsWindows()
            || !GetFileInformationByHandleEx(file, fileIdInfo, out NativeFileId info, (uint)Marshal.SizeOf<NativeFileId>())
            || (info.Low == 0 && info.High == 0)) return null;
        return new(info.Volume, info.Low, info.High);
    }

    public static Times? GetTimes(SafeFileHandle file)
    {
        const int fileBasicInfo = 0;
        if (!OperatingSystem.IsWindows()
            || !GetFileInformationByHandleEx(file, fileBasicInfo, out NativeBasicInfo info, (uint)Marshal.SizeOf<NativeBasicInfo>()))
            return null;
        return new(info.LastWrite, info.Change);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeFileId
    {
        public ulong Volume;
        public ulong Low;
        public ulong High;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeBasicInfo
    {
        public long Creation;
        public long LastAccess;
        public long LastWrite;
        public long Change;
        public uint Attributes;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int informationClass,
        out NativeFileId information, uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int informationClass,
        out NativeBasicInfo information, uint size);
}
