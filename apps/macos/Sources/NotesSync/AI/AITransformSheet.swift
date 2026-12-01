import SwiftUI
import NotesSyncCore

@MainActor
@Observable
final class TransformRunner {
    enum State: Equatable {
        case input
        case running
        case result(String)
        case failed(AIFailure)
    }

    var state: State = .input
    var instruction = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(app: AppModel, job: AIJob) {
        let source: String
        switch job.target {
        case .selection(let s): source = s.text
        case .page: source = app.editor.pageMarkdown
        }
        guard let api = app.api else { state = .failed(.offline); return }
        state = .running
        let action = job.action
        let instruction = self.instruction
        let pageID = job.pageID
        task?.cancel()
        task = Task { [weak self] in
            do {
                let r = try await api.transform(action: action, text: source, instruction: instruction, pageId: pageID)
                await MainActor.run { self?.state = .result(r.result.trimmingCharacters(in: .whitespacesAndNewlines)) }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self?.state = .failed(AIFailure(error)) }
            }
        }
    }

    func cancel() { task?.cancel() }
}

/// Runs one AI action on the selection or the whole page and previews the result.
struct AITransformSheet: View {
    @Environment(AppModel.self) private var app
    let job: AIJob
    @State private var runner = TransformRunner()
    @FocusState private var instructionFocused: Bool

    private var targetLabel: String {
        switch job.target {
        case .selection(let s): return "Selection · \(s.text.count) characters"
        case .page: return "Whole page · \(app.currentPage?.page.displayTitle ?? "")"
        }
    }

    var body: some View {
        @Bindable var runner = runner
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: job.action.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Theme.accent.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.action.title.replacingOccurrences(of: "…", with: "")).font(.headline)
                    Text(targetLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }

            switch runner.state {
            case .input:
                VStack(alignment: .leading, spacing: 8) {
                    Text(job.action == .translate ? "Translate into which language?" : "What should AI do?")
                        .font(.callout).foregroundStyle(.secondary)
                    TextField(job.action == .translate ? "e.g. German" : "e.g. Rewrite as a friendly email",
                              text: $runner.instruction, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .focused($instructionFocused)
                        .onSubmit(start)
                }
            case .running:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Working on it…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            case .result(let md):
                ScrollView {
                    MarkdownView(markdown: md, fontSize: 14, onOpenPage: { app.open($0) })
                        .padding(14)
                }
                .frame(minHeight: 160, maxHeight: 340)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            case .failed(let f):
                VStack(alignment: .leading, spacing: 8) {
                    Label(f == .offline ? "AI needs a connection" : "AI couldn’t finish", systemImage: f == .offline ? "wifi.slash" : "exclamationmark.triangle")
                        .font(.headline)
                    Text(f.message).foregroundStyle(.secondary)
                    Text(f == .offline ? "Your notes are safe. Try again when the server is reachable." : "")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            HStack {
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                switch runner.state {
                case .input:
                    Button("Run") { start() }.keyboardShortcut(.defaultAction).disabled(runner.instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                case .running:
                    EmptyView()
                case .result(let md):
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(md, forType: .string)
                        app.showToast("Copied")
                    }
                    Button("Try again") { start() }
                    if job.action != .continue, !app.editor.readOnly {
                        Button("Replace") { apply(md, replace: true) }
                    }
                    Button("Insert below") { apply(md, replace: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(app.editor.readOnly)
                case .failed:
                    Button("Try again") { start() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if job.action.needsInstruction { instructionFocused = true } else { start() }
        }
        .onDisappear { runner.cancel() }
    }

    private func start() {
        runner.run(app: app, job: job)
    }

    private func apply(_ markdown: String, replace: Bool) {
        switch job.target {
        case .selection(let s):
            app.editor.selection = s
            app.editor.insertMarkdown(markdown, replacingSelection: replace, replacePage: false)
        case .page:
            app.editor.selection = nil
            app.editor.insertMarkdown(markdown, replacingSelection: false, replacePage: replace)
        }
        app.showToast(replace ? "Replaced" : "Inserted below")
        close()
    }

    private func close() {
        runner.cancel()
        app.transformJob = nil
    }
}
