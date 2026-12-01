import Foundation
import Observation
import NotesSyncCore

struct AIJob: Identifiable {
    enum Target {
        case selection(TextSelection)
        case page
    }
    let id = UUID()
    var action: TransformAction
    var target: Target
    var pageID: String
}

/// Why an AI call failed, in words the user can act on.
enum AIFailure: Equatable {
    case offline
    case unavailable(String)
    case failed(String)

    init(_ error: Error) {
        if let e = error as? APIError {
            if e.isOffline || e == .notLoggedIn { self = .offline }
            else if e.isAIUnavailable { self = .unavailable(e.localizedDescription) }
            else { self = .failed(e.localizedDescription) }
        } else {
            self = .failed(error.localizedDescription)
        }
    }

    var message: String {
        switch self {
        case .offline: return "AI needs a connection to your server."
        case .unavailable(let m): return m.isEmpty ? "The AI service on your server is not available right now." : m
        case .failed(let m): return m
        }
    }
}

/// State of the "Ask AI" inspector: the chat, its scope, and the related-pages list.
@MainActor
@Observable
final class AIModel {
    enum Scope: String, CaseIterable, Identifiable {
        case page = "This page"
        case all = "All notes"
        var id: String { rawValue }
    }

    struct Message: Identifiable, Equatable {
        enum Role { case user, assistant }
        let id = UUID()
        var role: Role
        var text: String
        var sources: [AskSource] = []
        var failure: AIFailure?
        var scopeLabel: String?
        var model: String?
    }

    enum RelatedState: Equatable { case idle, loading, loaded, failed(AIFailure) }

    @ObservationIgnored weak var app: AppModel?
    var messages: [Message] = []
    var scope: Scope = .page
    var input = ""
    var isBusy = false
    var related: [SearchResult] = []
    var relatedState: RelatedState = .idle
    @ObservationIgnored private var relatedFor: String?
    @ObservationIgnored private var askTask: Task<Void, Never>?

    func reset() {
        askTask?.cancel()
        messages = []
        related = []
        relatedState = .idle
        relatedFor = nil
        input = ""
        isBusy = false
    }

    func pageChanged(to id: String) {
        related = []
        relatedState = .idle
        relatedFor = nil
        if app?.showInspector == true { refreshRelated() }
    }

    func clearChat() {
        askTask?.cancel()
        messages = []
        isBusy = false
    }

    // MARK: Ask

    func send(_ question: String? = nil) {
        let q = (question ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isBusy, let app else { return }
        input = ""
        let pageID = scope == .page ? app.currentPageID : nil
        var label = "All notes"
        if scope == .page { label = app.currentPage?.page.displayTitle ?? "This page" }
        messages.append(Message(role: .user, text: q, scopeLabel: label))
        isBusy = true
        guard let api = app.api else {
            finish(failure: .offline)
            return
        }
        askTask = Task { [weak self] in
            do {
                let r = try await api.ask(question: q, pageId: pageID, limit: 8)
                await MainActor.run {
                    self?.messages.append(Message(role: .assistant, text: r.answer, sources: r.sources, model: r.model))
                    self?.isBusy = false
                }
            } catch is CancellationError {
                await MainActor.run { self?.isBusy = false }
            } catch {
                await MainActor.run { self?.finish(failure: AIFailure(error)) }
            }
        }
    }

    private func finish(failure: AIFailure) {
        messages.append(Message(role: .assistant, text: "", failure: failure))
        isBusy = false
    }

    func retryLast() {
        guard !isBusy else { return }
        if let last = messages.last, last.failure != nil { messages.removeLast() }
        if let q = messages.last(where: { $0.role == .user })?.text {
            if let i = messages.lastIndex(where: { $0.role == .user }) { messages.remove(at: i) }
            send(q)
        }
    }

    // MARK: Related pages

    func refreshRelated() {
        guard let app, let id = app.currentPageID else { return }
        if relatedFor == id, relatedState == .loaded || relatedState == .loading { return }
        guard let api = app.api else { relatedState = .failed(.offline); return }
        relatedFor = id
        relatedState = .loading
        Task { [weak self] in
            do {
                let results = try await api.related(pageId: id, limit: 5)
                await MainActor.run {
                    guard let self, self.relatedFor == id else { return }
                    self.related = results.filter { app.tree.isLive($0.pageId) }
                    self.relatedState = .loaded
                }
            } catch {
                await MainActor.run {
                    guard let self, self.relatedFor == id else { return }
                    self.related = []
                    self.relatedState = .failed(AIFailure(error))
                    self.relatedFor = nil
                }
            }
        }
    }
}
