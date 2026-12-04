import Testing
@testable import EgronUI

@MainActor
@Suite("Dock icon") struct DockIconTests {
    @Test(arguments: [false, true], [false, true])
    func theDockIconHidesOnlyWhenOffWithTheMenuBarIconAndNoWindow(dockIconOn: Bool, menuBarIconShown: Bool) {
        for hasOpenWindow in [false, true] {
            let shows = DockIconController.showsDockIcon(dockIconOn: dockIconOn, menuBarIconShown: menuBarIconShown, hasOpenWindow: hasOpenWindow)
            #expect(shows == (dockIconOn || !menuBarIconShown || hasOpenWindow))
        }
        #expect(!DockIconController.showsDockIcon(dockIconOn: false, menuBarIconShown: true, hasOpenWindow: false))
    }

    @Test func onlyOpenOrMinimizedRealWindowsCount() {
        // Main, Settings, What Was Blocked.
        #expect(DockIconController.keepsDockIcon(isPanel: false, isTitled: true, isVisible: true, isMiniaturized: false))
        #expect(DockIconController.keepsDockIcon(isPanel: false, isTitled: true, isVisible: false, isMiniaturized: true))
        #expect(!DockIconController.keepsDockIcon(isPanel: false, isTitled: true, isVisible: false, isMiniaturized: false))
        // The alert panel while it floats, and when minimized to the Dock.
        #expect(!DockIconController.keepsDockIcon(isPanel: true, isTitled: true, isVisible: true, isMiniaturized: false))
        #expect(DockIconController.keepsDockIcon(isPanel: true, isTitled: true, isVisible: false, isMiniaturized: true))
        // Status bar item windows.
        #expect(!DockIconController.keepsDockIcon(isPanel: false, isTitled: false, isVisible: true, isMiniaturized: false))
    }
}
