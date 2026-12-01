import SwiftUI
import NotesSyncCore

/// ⌘K: type to find a page. Online it asks the server (hybrid keyword + semantic search); offline it
/// uses the local full-text index. Also used to pick a page to link to.
struct QuickSwitcherView: View {
    @Environment(AppModel.self) private var app
    var picker: PagePicker?
    let dismiss: () -> Void

    @State private var query = ""
    @State private var results: [SwitcherResult] = []
    @State private var selected = 0
    @State private var searchingServer = false
    @State private var usedServer = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: picker == nil ? "magnifyingglass" : "link").foregroundStyle(.secondary)
                    TextField(picker == nil ? "Search pages…" : "Link to a page…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 18))
                        .focused($focused)
                        .onSubmit(openSelected)
                    if searchingServer { ProgressView().controlSize(.small) }
                    else if usedServer { Image(systemName: "sparkles").foregroundStyle(Theme.accent).help("Smart search on your server") }
                    else if !query.isEmpty && !app.aiAvailable { Text("offline").font(.caption).foregroundStyle(.secondary).help("Searching this Mac only") }
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                Divider()
                if results.isEmpty {
                    Text(query.isEmpty ? "No pages yet" : "No pages match “\(query)”")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 28)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                if query.isEmpty { Text("Recent").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8) }
                                ForEach(Array(results.enumerated()), id: \.element.id) { i, r in
                                    row(r, selected: i == selected)
                                        .id(r.id)
                                        .onTapGesture { selected = i; openSelected() }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: selected) { _, new in if let r = results[safe: new] { proxy.scrollTo(r.id) } }
                    }
                }
                Divider()
                HStack(spacing: 14) {
                    hint("↑↓", "navigate"); hint("↩", "open"); hint("esc", "close")
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 7)
                .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 580)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.3), radius: 28, y: 12)
            .padding(.top, 90)
        }
        .onAppear { focused = true; results = app.recentResults() }
        .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        .onKeyPress(.downArrow) { selected = min(max(0, results.count - 1), selected + 1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .task(id: query) { await search() }
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1).background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
            Text(text)
        }
    }

    private func row(_ r: SwitcherResult, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(r.icon ?? "📄").font(.system(size: 18)).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if !r.path.isEmpty { Text(r.path).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                if !r.snippet.isEmpty {
                    Text(QuickSwitcherView.highlight(r.snippet)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.accent.opacity(0.16) : .clear))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    private func openSelected() {
        guard let r = results[safe: selected] else { return }
        dismiss()
        if let picker, let lp = app.tree.page(r.pageID) { picker.onPick(lp) } else { app.open(r.pageID) }
    }

    @MainActor
    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        selected = 0
        usedServer = false
        if q.isEmpty {
            results = app.recentResults()
            searchingServer = false
            return
        }
        let local = app.localResults(q)
        results = local
        guard app.api != nil else { return }
        // Debounce, then ask the server.
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        searchingServer = true
        let server = await app.serverResults(q)
        guard !Task.isCancelled else { return }
        searchingServer = false
        if let server {
            usedServer = true
            let seen = Set(server.map(\.pageID))
            // Server order first, then anything only the local index found (e.g. unsynced edits).
            results = server + local.filter { !seen.contains($0.pageID) }
            selected = 0
        }
    }

    static func highlight(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        var rest = Substring(snippet.replacingOccurrences(of: "\n", with: " "))
        while let open = rest.range(of: "<mark>") {
            out += AttributedString(String(rest[..<open.lowerBound]))
            rest = rest[open.upperBound...]
            if let close = rest.range(of: "</mark>") {
                var m = AttributedString(String(rest[..<close.lowerBound]))
                m.font = .system(size: 12, weight: .bold)
                m.foregroundColor = Theme.accent
                out += m
                rest = rest[close.upperBound...]
            }
        }
        out += AttributedString(String(rest))
        return out
    }
}
