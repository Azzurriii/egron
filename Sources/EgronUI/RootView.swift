import SwiftUI
import EgronCore

/// The main window: sidebar plus the screen for `AppModel.route`.
public struct RootView: View {
    @Environment(AppModel.self) private var model

    public init() {}

    public var body: some View {
        if let error = model.databaseError {
            DatabaseUnavailable(error: error).frame(minWidth: 600, minHeight: 400)
        } else {
            mainWindow
        }
    }

    private var mainWindow: some View {
        @Bindable var model = model
        return NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
        } detail: {
            Group {
                if model.isLoaded {
                    RouteContent(route: model.route)
                        .modifier(RouteSearch(route: model.route))
                } else {
                    ProgressView("Loading…")
                }
            }
            // Loading and switching screens must not resize the navigation split's detail column.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .frame(minWidth: 1100, minHeight: 700)
        // On the window, not the sidebar, so they still appear while the sidebar is collapsed.
        .modifier(RuleGroupPrompts())
        .sheet(item: $model.proPrompt) { feature in ProUpgradeSheet(feature: feature) }
        .sheet(isPresented: Binding(get: { model.isLoaded && model.onboardingPlan != nil },
                                    set: { if !$0 && model.onboardingPlan != nil { model.closeOnboarding() } })) {
            OnboardingView().interactiveDismissDisabled()
        }
        .alert("Allow Apple services?", isPresented: Binding(get: { model.isLoaded && model.onboardingPlan == nil && model.lastError == nil && model.appleServicesOfferPending },
                                                             set: { if !$0 && model.appleServicesOfferPending { model.declineAppleServicesOffer() } })) {
            Button("Allow Apple Services") { model.acceptAppleServicesOffer() }
            Button("Don’t Allow", role: .cancel) { model.declineAppleServicesOffer() }
        } message: {
            Text("macOS connects in the background for iCloud, push notifications, time and software update. Egron can allow these with a built-in rule group that you can turn off in Rules. Apps you open, such as Safari and Mail, still follow your mode. You can also add it later in the rule editor.")
        }
        .alert("Block known trackers?", isPresented: Binding(get: { model.isLoaded && model.onboardingPlan == nil && model.lastError == nil && !model.appleServicesOfferPending && model.trackerListOfferPending },
                                                             set: { if !$0 && model.trackerListOfferPending { model.declineTrackerListOffer() } })) {
            Button("Block Trackers") { model.acceptTrackerListOffer() }
            Button("Not Now", role: .cancel) { model.declineTrackerListOffer() }
        } message: {
            Text("Egron includes a list of known analytics, advertising and crash reporting servers. Turning it on blocks them for every app. You can turn it off in Blocklists or Settings, and allow single servers as exceptions.")
        }
        .task { await model.start() }
    }
}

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
        case .trackers: TrackersScreen()
        }
    }
}

struct RouteSearch: ViewModifier {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    let route: Route

    func body(content: Content) -> some View {
        @Bindable var model = model
        if route == .networkMonitor, let prompt = route.searchPrompt {
            content
                .searchable(text: connectionText, tokens: connectionTokens, prompt: prompt) { token in
                    Text(token.term.text)
                }
                .searchSuggestions {
                    ForEach(model.searchCompletions(for: connectionText.wrappedValue)) { completion in
                        Text(completion.label).searchCompletion(completion.text)
                    }
                }
                .searchFocused($focused)
                .onChange(of: model.searchFocusToken) { focused = true }
        } else if let prompt = route.searchPrompt {
            content
                .searchable(text: $model.searchText, prompt: prompt)
                .searchFocused($focused)
                .onChange(of: model.searchFocusToken) { focused = true }
        } else {
            content
        }
    }

    /// The Network Monitor's field shows finished field terms such as `app:Slack` as tokens. `searchText` keeps the
    /// whole query, so everything that sets it (Show Related, navigation, clearing) works unchanged.
    private var connectionTokens: Binding<[SearchToken]> {
        Binding(get: { ConnectionQuery.split(model.searchText).tokens.enumerated().map { SearchToken(id: $0.offset, term: $0.element) } },
                set: { model.searchText = ConnectionQuery.join(tokens: $0.map(\.term), rest: ConnectionQuery.split(model.searchText).rest) })
    }

    private var connectionText: Binding<String> {
        Binding(get: { ConnectionQuery.split(model.searchText).rest },
                set: { model.searchText = ConnectionQuery.join(tokens: ConnectionQuery.split(model.searchText).tokens, rest: $0) })
    }
}

struct SearchToken: Identifiable, Hashable {
    let id: Int
    let term: ConnectionQuery.Term
}

#Preview("Root") {
    RootView().environment(AppModel.preview).frame(width: 1280, height: 800)
}
