import Foundation

/// A read-only snapshot of the page hierarchy: what the sidebar, breadcrumbs, Favorites and Trash show.
/// Pages whose parent is unknown locally are treated as top level.
public struct PageTree: Sendable {
    public let pages: [String: LocalPage]
    private let kids: [String: [String]]
    private let rootIDs: [String]
    private let hiddenIDs: Set<String>

    public static func order(_ a: LocalPage, _ b: LocalPage) -> Bool {
        if a.page.sortOrder != b.page.sortOrder { return a.page.sortOrder < b.page.sortOrder }
        if a.page.createdAt != b.page.createdAt { return a.page.createdAt < b.page.createdAt }
        return a.page.id < b.page.id
    }

    public init(_ all: [LocalPage]) {
        var byID: [String: LocalPage] = [:]
        for p in all { byID[p.id] = p }
        pages = byID

        // Group (live and trashed alike) by effective parent.
        var groups: [String: [LocalPage]] = [:]
        var top: [LocalPage] = []
        for p in all {
            if let pid = p.page.parentId, byID[pid] != nil, pid != p.id { groups[pid, default: []].append(p) } else { top.append(p) }
        }
        kids = groups.mapValues { $0.sorted(by: PageTree.order).map(\.id) }
        rootIDs = top.sorted(by: PageTree.order).map(\.id)

        // Hidden = trashed/purged itself or anywhere above.
        var hidden: Set<String> = []
        func walk(_ id: String, parentHidden: Bool, depth: Int) {
            guard depth < 200, let p = byID[id] else { return }
            let h = parentHidden || p.page.deletedAt != nil || p.page.purged
            if h { hidden.insert(id) }
            for c in groups[id] ?? [] { walk(c.id, parentHidden: h, depth: depth + 1) }
        }
        for r in top { walk(r.id, parentHidden: false, depth: 0) }
        hiddenIDs = hidden
    }

    public func page(_ id: String) -> LocalPage? { pages[id] }

    /// Not in the Trash, directly or through an ancestor.
    public func isLive(_ id: String) -> Bool { pages[id] != nil && !hiddenIDs.contains(id) }

    public func roots() -> [LocalPage] { rootIDs.compactMap { pages[$0] }.filter { isLive($0.id) } }

    public func children(of id: String) -> [LocalPage] {
        (kids[id] ?? []).compactMap { pages[$0] }.filter { isLive($0.id) }
    }

    public func childCount(of id: String) -> Int { children(of: id).count }

    /// From the top level down to (not including) `id`.
    public func ancestors(of id: String) -> [LocalPage] {
        var out: [LocalPage] = []
        var cur = pages[id]?.page.parentId
        var n = 0
        while let c = cur, let p = pages[c], n < 100 {
            out.append(p)
            cur = p.page.parentId
            n += 1
        }
        return out.reversed()
    }

    public func descendants(of id: String) -> [LocalPage] {
        var out: [LocalPage] = []
        var stack = kids[id] ?? []
        var seen: Set<String> = [id]
        while let n = stack.popLast() {
            guard seen.insert(n).inserted, let p = pages[n] else { continue }
            out.append(p)
            stack.append(contentsOf: kids[n] ?? [])
        }
        return out
    }

    public func favorites() -> [LocalPage] {
        pages.values.filter { $0.page.isFavorite && isLive($0.id) }
            .sorted { $0.page.title.localizedCaseInsensitiveCompare($1.page.title) == .orderedAscending }
    }

    /// Pages to list in the Trash: trashed pages whose parent is not itself trashed.
    public func trashRoots() -> [LocalPage] {
        pages.values.filter { p in
            guard p.page.deletedAt != nil, !p.page.purged else { return false }
            let above = ancestors(of: p.id)
            return !above.contains { $0.page.deletedAt != nil || $0.page.purged }
        }.sorted { ($0.page.deletedAt ?? .now) > ($1.page.deletedAt ?? .now) }
    }

    /// Rows for a flat outline: the page, its depth, and whether it has live children.
    public func outline(expanded: Set<String>) -> [(page: LocalPage, depth: Int, hasChildren: Bool)] {
        var rows: [(LocalPage, Int, Bool)] = []
        func visit(_ p: LocalPage, depth: Int) {
            let kids = children(of: p.id)
            rows.append((p, depth, !kids.isEmpty))
            if expanded.contains(p.id) { for k in kids { visit(k, depth: depth + 1) } }
        }
        for r in roots() { visit(r, depth: 0) }
        return rows
    }
}
