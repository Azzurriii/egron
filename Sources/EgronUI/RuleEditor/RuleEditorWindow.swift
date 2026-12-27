import SwiftUI

/// Content of the rule editor window: edits `AppModel.ruleEditorRequest` and closes when it is cleared.
/// Closing the window cancels, like the Cancel button.
public struct RuleEditorWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    public init() {}

    public var body: some View {
        Group {
            if let request = model.ruleEditorRequest {
                // A new request replaces the draft rather than editing the old one.
                RuleEditorForm(request: request).id(request.id)
                    .navigationTitle(LocalizedStringKey(request.title))
                    .navigationSubtitle(request.context ?? "")
            }
        }
        .onAppear { if model.ruleEditorRequest == nil { dismissWindow() } }
        .onChange(of: model.ruleEditorRequest == nil) { _, cleared in if cleared { dismissWindow() } }
        .onDisappear { model.dismissRuleEditor() }
    }
}
