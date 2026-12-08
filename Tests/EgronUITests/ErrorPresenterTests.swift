import Testing
import AppKit
@testable import EgronUI

@MainActor
@Suite("Error presenter")
struct ErrorPresenterTests {
    @Test func sheetsOnlyOntoWindowsTheUserWorksIn() {
        #expect(ErrorPresenter.hosts(isVisible: true, isTitled: true, isPanel: false, isSheet: false, level: .normal))
        // The rule editor floats above the connection alert.
        #expect(ErrorPresenter.hosts(isVisible: true, isTitled: true, isPanel: false, isSheet: false, level: .floating))
        // The connection alert and the menu bar panel.
        #expect(!ErrorPresenter.hosts(isVisible: true, isTitled: true, isPanel: true, isSheet: false, level: .floating))
        #expect(!ErrorPresenter.hosts(isVisible: true, isTitled: false, isPanel: false, isSheet: false, level: .statusBar))
        #expect(!ErrorPresenter.hosts(isVisible: true, isTitled: true, isPanel: false, isSheet: false, level: .statusBar))
        #expect(!ErrorPresenter.hosts(isVisible: false, isTitled: true, isPanel: false, isSheet: false, level: .normal))
        #expect(!ErrorPresenter.hosts(isVisible: true, isTitled: true, isPanel: false, isSheet: true, level: .normal))
    }

}
