#!/bin/zsh
# Run in a logged-in macOS 27.0.x test VM after onboarding. This uses the real
# window and its toolbar, which windowless layout tests cannot exercise (#106).
# Quit Egron first. The app stays open and may remember the test window size.
set -eu
if pgrep -x Egron >/dev/null; then
    echo "Quit Egron before testing." >&2
    exit 1
fi

open "${1:-/Applications/Egron.app}" --args -SUEnableAutomaticChecks NO \
    -lastRoute networkMonitor -egron.monitor.showInspector YES \
    "-NSWindow Frame main-AppWindow-1" "480 260 1100 700 0 0 2240 1230 "

# Count only a visible main window at the requested width. A prompt or a
# surviving menu bar process would otherwise make a failed launch look healthy.
sleep 3
pid=$(pgrep -x Egron)
check_window() {
    osascript -l JavaScript - "$pid" <<'JS'
ObjC.import("CoreGraphics")
function run(argv) {
    const windows = ObjC.deepUnwrap(ObjC.castRefToObject(
        $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)))
    const main = windows.find(w => w.kCGWindowOwnerPID === Number(argv[0]) &&
        w.kCGWindowBounds.Width === 1100 && w.kCGWindowBounds.Height >= 700)
    if (!main) throw Error("Expected a visible 1100-point Egron window")
    return JSON.stringify(main.kCGWindowBounds)
}
JS
}
check_window
# The original crash typically took about 12 seconds.
sleep 20
check_window
