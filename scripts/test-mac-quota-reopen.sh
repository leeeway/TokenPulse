#!/usr/bin/env bash
set -euo pipefail

app="$(cd "$1" && pwd)"
work=$(mktemp -d "/private/tmp/tokenpulse-quota-reopen.XXXXXX")
app_pid=
host_pid=
focus_pid=
cleanup() {
    for pid in "$app_pid" "$host_pid" "$focus_pid"; do
        if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
    done
    rm -rf "$work"
}
trap cleanup EXIT

swiftc -module-cache-path "$work/module-cache" -parse-as-library -O scripts/test-mac-quota-reopen.swift -o "$work/test-quota"
make_fixture() {
    local bundle="$1" identifier="$2"
    mkdir -p "$bundle/Contents/MacOS"
    cp "$work/test-quota" "$bundle/Contents/MacOS/Fixture"
    cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundleName</key><string>TokenPulse test fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    codesign --force --sign - "$bundle"
}
make_fixture "$work/AntigravityFixture.app" com.google.antigravity
make_fixture "$work/FocusFixture.app" io.github.leeeway.TokenPulse.TestFocus
open -n "$work/FocusFixture.app"
open -n "$work/AntigravityFixture.app"
wait_for_fixture() {
    local bundle="$1" pid
    for _ in {1..24}; do
        pid=$(pgrep -f "^$bundle/Contents/MacOS/Fixture( |$)" | head -1 || true)
        if [ -n "$pid" ]; then printf '%s\n' "$pid"; return; fi
        sleep 0.25
    done
    echo "Fixture did not start: $bundle" >&2
    return 1
}
focus_pid=$(wait_for_fixture "$work/FocusFixture.app")
host_pid=$(wait_for_fixture "$work/AntigravityFixture.app")

profile="$work/home"
snapshot="$profile/Library/Application Support/TokenPulse/antigravity-quota.json"
mkdir -p "$(dirname "$snapshot")"
"$work/test-quota" seed "$snapshot"
env HOME="$profile" CFFIXED_USER_HOME="$profile" \
    /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network-outbound)' \
    "$app/Contents/MacOS/TokenPulse" -showsAntigravityOverlay YES -quotaNotificationsEnabled NO &
app_pid=$!
env HOME="$profile" CFFIXED_USER_HOME="$profile" "$work/test-quota" run "$snapshot" "$app_pid" \
    "$work/AntigravityFixture.app" "$work/FocusFixture.app"
