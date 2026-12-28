import SwiftUI
import Charts
import EgronCore

/// Dragging across a chart chooses a span of time. Swift Charts reports the span while the drag lasts; it is handed
/// to `commit` when the drag ends, or once it stops changing.
struct ChartRangeSelection: ViewModifier {
    @Binding var draft: ClosedRange<Date>?
    /// The span in use. Clearing it elsewhere clears the chart's draft too.
    let selection: ClosedRange<Date>?
    let commit: (ClosedRange<Date>) -> Void
    @State private var pending: ClosedRange<Date>?
    @State private var settle: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .chartXSelection(range: $draft)
            .onChange(of: draft) { _, new in
                settle?.cancel()
                guard let new else { finish(); return }
                pending = new
                settle = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !Task.isCancelled { finish() }
                }
            }
            .onChange(of: selection) { _, new in
                if new == nil { settle?.cancel(); pending = nil; draft = nil }
            }
    }

    private func finish() {
        guard let range = pending else { return }
        pending = nil
        if range.upperBound.timeIntervalSince(range.lowerBound) >= 1 { commit(range) }
    }
}

enum TimeSelection {
    /// The part of `range` inside `domain`, so a mark never widens a chart's axis.
    static func clamped(_ range: ClosedRange<Date>?, to domain: ClosedRange<Date>?) -> ClosedRange<Date>? {
        guard let range, let domain else { return nil }
        let lower = max(range.lowerBound, domain.lowerBound), upper = min(range.upperBound, domain.upperBound)
        return lower < upper ? lower ... upper : nil
    }

    /// "14:02 to 14:05", "13 Dec, 23:00 to 14 Dec, 01:00" or "3 Dec to 9 Dec".
    static func text(_ range: ClosedRange<Date>, calendar: Calendar = .current) -> String {
        let lower = range.lowerBound, upper = range.upperBound
        let time = Date.FormatStyle.dateTime.hour().minute()
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        if calendar.isDate(lower, inSameDayAs: upper) { return span(lower.formatted(time), upper.formatted(time)) }
        if upper.timeIntervalSince(lower) < 2 * 86_400 {
            return span(lower.formatted(day.hour().minute()), upper.formatted(day.hour().minute()))
        }
        // Whole days end at the next midnight: name the last day the span covers.
        return span(lower.formatted(day), upper.addingTimeInterval(-1).formatted(day))
    }

    static func span(_ start: String, _ end: String) -> String {
        String(localized: "\(start) to \(end)", comment: "From one time or date to another: “14:02 to 14:05”.")
    }
}

/// Shows the selected span in a toolbar and clears it when clicked.
struct TimeSelectionButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let selection = model.timeSelection {
            let text = TimeSelection.text(selection)
            Button { model.timeSelection = nil } label: {
                Label(text, systemImage: "xmark.circle.fill").labelStyle(.titleAndIcon)
            }
            .help("Clear Time Selection")
            .accessibilityLabel("Clear time selection, \(text)")
        }
    }
}
