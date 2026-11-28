import SwiftUI
import EgronCore

/// The main window: native sidebar + the screen for `AppModel.route`.
/// Owns the toolbar search field and the rule editor sheet; screens own their own toolbar items and inspectors.
public struct RootView: View {
    @Environment(AppModel.self) private var model

    public init() {}

    public var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
        } detail: {
            Group {
                if model.isLoaded {
                    RouteContent(route: model.route)
                        .modifier(RouteSearch(route: model.route))
                } else {
                    ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 1100, minHeight: 700)
        .sheet(item: $model.ruleEditorRequest) { request in RuleEditorSheet(request: request) }
        .sheet(item: $model.proPrompt) { feature in ProUpgradeSheet(feature: feature) }
        .alert(model.lastError?.title ?? "Error", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } }),
               presenting: model.lastError) { _ in Button("OK", role: .cancel) {} } message: { Text($0.message) }
        .task { await model.start() }
    }
}

/// Maps a `Route` to its screen. Screens are zero-argument views that read `AppModel` from the environment.
struct RouteContent: View {
    let route: Route
    var body: some View {
        switch route {
        case .networkMonitor: NetworkMonitorScreen()
        case .traffic: TrafficScreen()
        case .map: MapScreen()
        case .rules: RulesScreen()
        case .applications: ApplicationsScreen()
        case .profiles: ProfilesScreen()
        case .blocklists: BlocklistsScreen()
        case .settings: SettingsScreen()
        }
    }
}

/// Adds the toolbar search field (⌘F) on routes that have one.
struct RouteSearch: ViewModifier {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    let route: Route

    func body(content: Content) -> some View {
        @Bindable var model = model
        if let prompt = route.searchPrompt {
            content
                .searchable(text: $model.searchText, prompt: prompt)
                .searchFocused($focused)
                .onChange(of: model.searchFocusToken) { focused = true }
        } else {
            content
        }
    }
}

#Preview("Root") {
    RootView().environment(AppModel.preview).frame(width: 1280, height: 800)
}
