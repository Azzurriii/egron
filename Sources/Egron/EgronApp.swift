import SwiftUI
import AppKit
import EgronUI
import EgronCore

@main
struct EgronApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @State private var model = AppRuntime.shared.model

    var body: some Scene {
        // Identified so the menu bar and alerts can reopen it.
        WindowGroup(Text(verbatim: "Egron"), id: AppModel.mainWindowID) {
            RootView()
                .environment(model)
                .onAppear { model.installWindowOpener(openWindow) }
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands { EgronCommands(model: model); WindowCommands(model: model); MapCommands() }

        // Floating like the alert panel, so the editor opened from an alert comes up in front of it.
        Window("Rule", id: AppModel.ruleEditorWindowID) {
            RuleEditorWindow().environment(model)
        }
        .windowLevel(.floating)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 760)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // Reachable from the menu bar panel and the Help menu.
        Window("What Was Blocked", id: AppModel.whatWasBlockedWindowID) {
            WhatWasBlockedView().environment(model)
        }
        .defaultSize(width: 600, height: 580)

        MenuBarExtra(isInserted: Binding(get: { model.settings.showMenuBarIcon }, set: { v in if v != model.settings.showMenuBarIcon { model.updateSettings { $0.showMenuBarIcon = v } } })) {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel(model: model).environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsContent().environment(model)
        }
        .defaultSize(width: 640, height: 640)
        .windowResizability(.contentMinSize)
    }
}

/// Objects that live as long as the process, independent of any window.
@MainActor
final class AppRuntime {
    static let shared = AppRuntime()

    let model: AppModel
    let alerts: AlertPanelController
    let errors: ErrorPresenter
    let dockIcon: DockIconController
    private let commands = CommandServer()

    private init() {
        model = Composition.make().model
        alerts = AlertPanelController(model: model)
        errors = ErrorPresenter(model: model)
        dockIcon = DockIconController(model: model)
    }

    func start() {
        alerts.start()
        errors.start()
        dockIcon.start()
        Task {
            await model.start()
            if model.databaseError == nil { await commands.start(model: model) }
        }
    }

    func stopCommands() {
        commands.stop()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppRuntime.shared.start()
    }

    /// Menu bar and alerts keep working with no window open.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppRuntime.shared.model.windowOpener?() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppRuntime.shared.stopCommands()
        let sessionEnding = Self.quitIsForSessionEnd()
        Task {
            let model = AppRuntime.shared.model
            if sessionEnding { await model.sessionWillEnd() }
            await model.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// True when the quit comes from a logout, restart or shut down that is under way. Asking for one only posts
    /// `willPowerOffNotification`, and another app can still cancel it then; the quit event comes once it proceeds.
    private static func quitIsForSessionEnd() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        let key = AEKeyword(kAEQuitReason)
        guard let reason = (event.attributeDescriptor(forKeyword: key) ?? event.paramDescriptor(forKeyword: key))?.typeCodeValue
        else { return false }
        return [kAELogOut, kAEReallyLogOut, kAERestart, kAEShutDown].map { OSType($0) }.contains(reason)
    }
}

struct EgronCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if let updater = model.softwareUpdater { CheckForUpdatesButton(updater: updater) }
        }
        CommandGroup(replacing: .appTermination) {
            if model.uninstaller != nil {
                Button("Uninstall Egron…") { model.uninstall() }
                Divider()
            }
            Button("Quit Egron") { model.quit() }.keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Rule…") { model.presentNewRuleEditor() }.keyboardShortcut("n", modifiers: .command)
                .disabled(!model.isLoaded || model.databaseError != nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find") { model.searchFocusToken += 1 }.keyboardShortcut("f", modifiers: .command)
        }
        CommandGroup(after: .help) {
            Button("What Was Blocked…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: AppModel.whatWasBlockedWindowID)
            }
            Divider()
            ReportProblemMenu(model: model)
        }
        CommandMenu("Go") {
            ForEach(Route.allCases.filter { $0.shortcutKey != nil }) { route in
                Button(route.title) { model.navigate(to: route) }.keyboardShortcut(route.shortcutKey!, modifiers: .command)
            }
        }
    }
}
