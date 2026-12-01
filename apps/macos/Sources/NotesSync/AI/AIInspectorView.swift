import SwiftUI
import NotesSyncCore

/// Right-hand panel: chat over your notes (this page or all of them) and related pages.
struct AIInspectorView: View {
    @Environment(AppModel.self) private var app
    @FocusState private var inputFocused: Bool

    var body: some View {
        @Bindable var ai = app.ai
        VStack(spacing: 0) {
            header
            Divider()
            if !app.aiAvailable { offlineBanner }
            chat
            inputBar
            Divider()
            relatedSection
        }
        .background(.background)
        .onChange(of: app.focusAskField) { _, _ in inputFocused = true }
        .onAppear { app.ai.refreshRelated() }
        .onChange(of: app.currentPageID) { _, _ in app.ai.refreshRelated() }
    }

    // MARK: Header

    private var header: some View {
        @Bindable var ai = app.ai
        return VStack(spacing: 10) {
            HStack {
                Label("Ask AI", systemImage: "sparkles").font(.headline).foregroundStyle(Theme.accent)
                Spacer()
                Button { app.ai.clearChat() } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .help("Clear conversation")
                    .disabled(app.ai.messages.isEmpty)
            }
            Picker("Scope", selection: $ai.scope) {
                ForEach(AIModel.Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if ai.scope == .page, let page = app.currentPage {
                Text("Answers use only “\(page.page.displayTitle)” and its sub-pages.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if ai.scope == .all {
                Text("Answers search across every note.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
    }

    private var offlineBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
            VStack(alignment: .leading, spacing: 1) {
                Text("AI needs a connection").font(.system(size: 12, weight: .semibold))
                Text("Your notes still work offline. Ask again once the server is reachable.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Retry") { app.syncNow() }.controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: Chat

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if app.ai.messages.isEmpty { emptyState }
                    ForEach(app.ai.messages) { m in
                        MessageView(message: m)
                            .id(m.id)
                    }
                    if app.ai.isBusy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading your notes…").font(.callout).foregroundStyle(.secondary)
                        }
                        .id("busy")
                    }
                }
                .padding(14)
            }
            .onChange(of: app.ai.messages.count) { _, _ in
                if let last = app.ai.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: app.ai.isBusy) { _, busy in if busy { withAnimation { proxy.scrollTo("busy", anchor: .bottom) } } }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask a question about your notes.").font(.callout).foregroundStyle(.secondary)
            ForEach(suggestions, id: \.self) { s in
                Button { app.ai.send(s) } label: {
                    HStack {
                        Image(systemName: "sparkle").font(.caption).foregroundStyle(Theme.accent)
                        Text(s).font(.callout).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .disabled(!app.aiAvailable)
            }
        }
    }

    private var suggestions: [String] {
        app.ai.scope == .page
            ? ["Summarize this page in three bullets", "What are the action items here?", "What is still open or undecided?"]
            : ["What did I write about this week?", "Which notes mention deadlines?", "Find my notes about ideas"]
    }

    private var inputBar: some View {
        @Bindable var ai = app.ai
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(app.ai.scope == .page ? "Ask about this page…" : "Ask about all notes…", text: $ai.input, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit { app.ai.send() }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
            Button { app.ai.send() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)).foregroundStyle(canSend ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Send (⌘↩)")
        }
        .padding(12)
    }

    private var canSend: Bool {
        !app.ai.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !app.ai.isBusy
    }

    // MARK: Related pages

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Related pages").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if app.ai.relatedState == .loading { ProgressView().controlSize(.mini) }
            }
            switch app.ai.relatedState {
            case .failed(let f):
                Text(f == .offline ? "AI needs a connection." : f.message).font(.caption).foregroundStyle(.secondary)
            case .loaded where app.ai.related.isEmpty:
                Text("Nothing related yet.").font(.caption).foregroundStyle(.secondary)
            default:
                ForEach(app.ai.related) { r in
                    Button { app.open(r.pageId) } label: {
                        HStack(spacing: 8) {
                            Text(app.tree.page(r.pageId)?.page.icon ?? "📄").font(.system(size: 14))
                            VStack(alignment: .leading, spacing: 0) {
                                Text(r.title.isEmpty ? "Untitled" : r.title).font(.system(size: 12.5)).lineLimit(1)
                                if let h = r.headingPath.last {
                                    Text(h).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MessageView: View {
    @Environment(AppModel.self) private var app
    let message: AIModel.Message

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 3) {
                Text(message.text)
                    .font(.system(size: 13.5))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.16)))
                if let label = message.scopeLabel {
                    Text(label).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            if let f = message.failure {
                failure(f)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    MarkdownView(markdown: message.text, onCitation: { n in
                        if message.sources.indices.contains(n - 1) { app.open(message.sources[n - 1].pageId) }
                    }, onOpenPage: { app.open($0) })
                    if !message.sources.isEmpty { sources }
                    HStack(spacing: 10) {
                        Button { copy(message.text) } label: { Label("Copy", systemImage: "doc.on.doc") }
                        Button { app.editor.insertMarkdown(message.text, replacingSelection: false, replacePage: false); app.showToast("Inserted into page") } label: { Label("Insert into page", systemImage: "arrow.down.doc") }
                            .disabled(app.editor.readOnly || app.currentPageID == nil)
                        Spacer()
                        if let m = message.model { Text(m).font(.system(size: 10)).foregroundStyle(.tertiary) }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sources").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(Array(message.sources.enumerated()), id: \.element.id) { i, s in
                Button { app.open(s.pageId) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(i + 1)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Theme.accent.opacity(0.18)))
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(sourceTitle(s)).font(.system(size: 12)).lineLimit(1)
                            if !s.snippet.isEmpty {
                                Text(s.snippet.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func sourceTitle(_ s: AskSource) -> String {
        let t = s.title.isEmpty ? (app.tree.page(s.pageId)?.page.displayTitle ?? "Untitled") : s.title
        return s.headingPath.isEmpty ? t : t + " › " + s.headingPath.joined(separator: " › ")
    }

    private func failure(_ f: AIFailure) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(f == .offline ? "AI needs a connection" : "AI couldn’t answer", systemImage: f == .offline ? "wifi.slash" : "exclamationmark.triangle")
                .font(.system(size: 12.5, weight: .semibold))
            Text(f.message).font(.system(size: 12)).foregroundStyle(.secondary)
            Button("Try again") { app.ai.retryLast() }.controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        app.showToast("Copied")
    }
}
