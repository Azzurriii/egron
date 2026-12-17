#!/bin/zsh
# Usage: scripts/test-inspector-launch.zsh [app-path] [route]
# Run in a logged-in macOS 27.0.x test VM after onboarding. This uses the real
# window and its toolbar, which windowless layout tests cannot exercise (#100, #106).
# Quit Egron first. The app stays open and may remember the test window size.
set -eu
route=${2:-networkMonitor}
case "$route" in
    networkMonitor|rules|applications|blocklists|trackers|map) ;;
    *) echo "Unknown inspector route: $route" >&2; exit 1 ;;
esac

if ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
    echo "Unlock the test desktop before launching Egron." >&2
    exit 1
fi
if pgrep -x 'Egron(App)?' >/dev/null; then
    echo "Quit Egron before testing." >&2
    exit 1
fi

open "${1:-/Applications/Egron.app}" --args -SUEnableAutomaticChecks NO \
    -lastRoute "$route" -egron.monitor.showInspector YES -egron.trackers.showInspector YES -map.panel YES \
    "-NSWindow Frame main-AppWindow-1" "480 260 1100 700 0 0 2240 1230 "

# Count only a visible main window at the requested width. A prompt or a
# surviving menu bar process would otherwise make a failed launch look healthy.
sleep 3
pid=$(pgrep -x 'Egron(App)?')
osascript -l JavaScript - "$pid" <<'JS'
ObjC.import("CoreGraphics")
function mainWindow(pid) {
    const windows = ObjC.deepUnwrap(ObjC.castRefToObject(
        $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)))
    return windows.find(w => w.kCGWindowOwnerPID === pid &&
        w.kCGWindowBounds.Width === 1100 && w.kCGWindowBounds.Height >= 700)
}

function run(argv) {
    const pid = Number(argv[0])
    // Wait for the opening animation to reach the restored width in a slow VM.
    for (let i = 0; i < 30 && !mainWindow(pid); i++) delay(0.5)
    if (!mainWindow(pid)) throw Error("Expected a visible 1100-point Egron window")
    // The original crash typically took about 12 seconds.
    delay(20)
    const main = mainWindow(pid)
    if (!main) throw Error("Egron closed or resized during the test")
    return JSON.stringify(main.kCGWindowBounds)
}
JS
