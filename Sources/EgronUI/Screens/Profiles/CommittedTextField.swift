import SwiftUI

/// A text field that edits a local draft and commits it on Return, when focus leaves, or when it disappears,
/// so each keystroke does not rewrite the stored value. An empty commit is rejected unless `allowsEmpty`.
struct CommittedTextField: View {
    let title: String
    let value: String
    var prompt: String?
    var allowsEmpty = false
    /// Set to true to focus the field (the field resets it to false).
    @Binding var requestFocus: Bool
    let onCommit: (String) -> Void

    @State private var draft: String
    @FocusState private var focused: Bool

    init(_ title: String, value: String, prompt: String? = nil, allowsEmpty: Bool = false,
         requestFocus: Binding<Bool> = .constant(false), onCommit: @escaping (String) -> Void) {
        self.title = title; self.value = value; self.prompt = prompt; self.allowsEmpty = allowsEmpty
        self._requestFocus = requestFocus; self.onCommit = onCommit
        self._draft = State(initialValue: value)
    }

    var body: some View {
        TextField(title, text: $draft, prompt: prompt.map { Text($0) })
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onChange(of: value) { _, new in if !focused { draft = new } }
            .onChange(of: requestFocus) { _, wanted in if wanted { focus() } }
            .onAppear { if requestFocus { focus() } }
            .onDisappear(perform: commit)
    }

    private func focus() {
        focused = true
        requestFocus = false
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != value else { draft = value; return }
        if trimmed.isEmpty && !allowsEmpty { draft = value; return }
        onCommit(trimmed)
        draft = trimmed
    }
}
