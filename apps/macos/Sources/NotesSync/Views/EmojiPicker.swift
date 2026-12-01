import SwiftUI

/// A searchable emoji grid. Names come from the Unicode character names, so "rocket", "book" and
/// "party" all work without shipping a data file.
enum EmojiCatalog {
    struct Item: Identifiable, Hashable {
        let emoji: String
        let name: String
        var id: String { emoji }
    }

    struct Group: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    static let groups: [Group] = {
        let ranges: [(String, ClosedRange<UInt32>)] = [
            ("Smileys & people", 0x1F600...0x1F64F),
            ("People & gestures", 0x1F90C...0x1F9FF),
            ("Animals & nature", 0x1F400...0x1F4FF),
            ("Objects & symbols", 0x1F500...0x1F5FF),
            ("Places & travel", 0x1F680...0x1F6FF),
            ("Misc", 0x1F300...0x1F3FF),
            ("More", 0x1FA70...0x1FAFF),
            ("Symbols", 0x2600...0x27BF),
            ("Arrows & shapes", 0x2B00...0x2BFF),
        ]
        var seen: Set<String> = []
        return ranges.compactMap { title, r in
            var items: [Item] = []
            for v in r {
                guard let s = Unicode.Scalar(v), s.properties.isEmoji else { continue }
                let str = s.properties.isEmojiPresentation ? String(s) : String(s) + "\u{FE0F}"
                guard seen.insert(str).inserted else { continue }
                let name = (s.properties.name ?? "").lowercased()
                items.append(Item(emoji: str, name: name))
            }
            return items.isEmpty ? nil : Group(title: title, items: items)
        }
    }()

    static let all: [Item] = groups.flatMap(\.items)

    static let suggestions = ["📄", "📝", "📚", "💡", "🎯", "✅", "📅", "🚀", "🧠", "🏠", "💼", "🎨", "🔧", "📊", "🌱", "⭐️", "❤️", "🔥", "🍎", "✈️"]
}

struct EmojiPicker: View {
    let current: String?
    let onPick: (String?) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var results: [EmojiCatalog.Item] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return EmojiCatalog.all.filter { $0.name.contains(q) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search emoji", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                Button("Random") {
                    onPick(EmojiCatalog.all.randomElement()?.emoji)
                }.controlSize(.small)
                if current != nil {
                    Button("Remove") { onPick(nil) }.controlSize(.small)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if query.isEmpty {
                        section("Suggested", EmojiCatalog.suggestions.map { EmojiCatalog.Item(emoji: $0, name: "") })
                        ForEach(EmojiCatalog.groups) { g in section(g.title, g.items) }
                    } else if results.isEmpty {
                        Text("No emoji match “\(query)”").foregroundStyle(.secondary).padding(.top, 20).frame(maxWidth: .infinity)
                    } else {
                        grid(results)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340, height: 380)
        .onAppear { searchFocused = true }
    }

    private func section(_ title: String, _ items: [EmojiCatalog.Item]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            grid(items)
        }
    }

    private func grid(_ items: [EmojiCatalog.Item]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 9), spacing: 2) {
            ForEach(items) { item in
                Button { onPick(item.emoji) } label: {
                    Text(item.emoji).font(.system(size: 22)).frame(width: 34, height: 34)
                }
                .buttonStyle(EmojiButtonStyle())
                .help(item.name.capitalized)
            }
        }
    }
}

private struct EmojiButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6).fill(configuration.isPressed ? Color.primary.opacity(0.14) : .clear))
            .contentShape(Rectangle())
    }
}
