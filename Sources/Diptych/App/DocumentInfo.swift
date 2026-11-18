import SwiftUI
import DiptychCore

/// Derived, display-only facts about the document in one window: its outline, the current section and
/// the status-bar counts. Kept apart from `WindowModel` so that a changing count redraws only the
/// sidebar and status bar, not the whole window.
@MainActor
final class DocumentInfo: ObservableObject {
    @Published private(set) var outline: [OutlineEntry] = []
    /// Index into `outline` of the section at the top of the reading position.
    @Published private(set) var currentIndex: Int?
    @Published private(set) var stats: TextStats = .zero
    /// Counts for the current selection; nil when nothing is selected.
    @Published private(set) var selection: TextStats?

    func setOutline(_ entries: [OutlineEntry], topLine: Double) {
        if entries != outline { outline = entries }
        setTopLine(topLine)
    }

    func setTopLine(_ line: Double) {
        let index = Outline.currentIndex(in: outline, atLine: line)
        if index != currentIndex { currentIndex = index }
    }

    func setStats(_ value: TextStats) { if value != stats { stats = value } }
    func setSelection(_ value: TextStats?) { if value != selection { selection = value } }
}

// MARK: - Outline sidebar

struct OutlineSidebar: View {
    /// Default (ideal) width; the user can drag the sidebar between 140 and 420 pt, or closed.
    static let width: CGFloat = 220
    @ObservedObject var info: DocumentInfo
    let onSelect: (OutlineEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Outline")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            if info.outline.isEmpty {
                Text("No headings")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Outline")
    }

    private var list: some View {
        let minLevel = info.outline.map(\.level).min() ?? 1
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(info.outline.enumerated()), id: \.element.id) { index, entry in
                        row(entry, index: index, minLevel: minLevel)
                    }
                }
                .padding(6)
            }
            .onChange(of: info.currentIndex) { _, newValue in
                guard let newValue, info.outline.indices.contains(newValue) else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(info.outline[newValue].id) }
            }
        }
    }

    private func row(_ entry: OutlineEntry, index: Int, minLevel: Int) -> some View {
        let isCurrent = index == info.currentIndex
        return Button { onSelect(entry) } label: {
            Text(entry.title)
                .font(.callout.weight(entry.level == minLevel ? .semibold : .regular))
                .lineLimit(2)
                .truncationMode(.tail)
                .padding(.leading, CGFloat(entry.level - minLevel) * 12)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isCurrent ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(entry.id)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .help(entry.title)
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @ObservedObject var info: DocumentInfo

    var body: some View {
        HStack(spacing: 14) {
            Text(summary(info.stats))
            Spacer(minLength: 12)
            if let selection = info.selection {
                Text("Selection: " + summary(selection, includeReadingTime: false))
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 22)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ stats: TextStats, includeReadingTime: Bool = true) -> String {
        var parts = [
            "\(stats.words.formatted()) \(stats.words == 1 ? "word" : "words")",
            "\(stats.characters.formatted()) \(stats.characters == 1 ? "character" : "characters")",
        ]
        if includeReadingTime { parts.append("\(stats.readingMinutes) min read") }
        return parts.joined(separator: " · ")
    }
}
