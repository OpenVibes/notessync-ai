import SwiftUI
import NotesSyncCore

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var serverText = ""
    @State private var serverMessage: String?
    @State private var serverOK = false
    @State private var testing = false

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            AIAccessView().tabItem { Label("AI access", systemImage: "key.horizontal") }
        }
        .frame(width: 600, height: 560)
        .onAppear { serverText = app.serverURLString }
    }

    private var general: some View {
        Form {
            Section("Server") {
                TextField("Server URL", text: $serverText, prompt: Text("http://your-server:8800"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveServer)
                HStack {
                    Button(testing ? "Testing…" : "Save and test", action: saveServer).disabled(testing || serverText.isEmpty)
                    if let m = serverMessage {
                        Label(m, systemImage: serverOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(serverOK ? .green : .red).font(.callout)
                    }
                }
                Text("Plain HTTP is fine on a private network such as Tailscale.").font(.caption).foregroundStyle(.secondary)
            }

            Section("Account") {
                LabeledContent("Signed in as") { Text(app.isLoggedIn ? app.knownUsername : "Not signed in").foregroundStyle(.secondary) }
                Button("Log out…", role: .destructive) { app.confirmLogout = true }.disabled(!app.isLoggedIn && !app.sessionExpired)
            }

            Section("Sync") {
                let s = app.syncStatus
                LabeledContent("Status") { Text(statusText(s)).foregroundStyle(.secondary) }
                LabeledContent("Last sync") {
                    Text(s.lastSync.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "Never").foregroundStyle(.secondary)
                }
                LabeledContent("Pending changes") { Text("\(s.pending)").foregroundStyle(.secondary) }
                LabeledContent("Conflict copies") { Text("\(s.conflicts)").foregroundStyle(.secondary) }
                HStack {
                    Button("Sync now") { app.syncNow() }.disabled(!app.isLoggedIn)
                    if s.state == .syncing { ProgressView().controlSize(.small) }
                }
            }

            Section("About") {
                LabeledContent("Version") { Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0").foregroundStyle(.secondary) }
                LabeledContent("Notes on this Mac") { Text("\(app.store.pageCount())").foregroundStyle(.secondary) }
                LabeledContent("Database") {
                    Text(LocalStore.defaultURL().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Log out of NotesSync AI?", isPresented: Bindable(app).confirmLogout, titleVisibility: .visible) {
            Button("Log out and delete local notes", role: .destructive) { Task { await app.logout() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every note from this Mac. Notes already synced stay on your server; changes that haven’t synced yet (\(app.syncStatus.pending)) will be lost.")
        }
    }

    private func statusText(_ s: SyncStatus) -> String {
        switch s.state {
        case .synced: return "Up to date"
        case .syncing: return "Syncing…"
        case .offline: return "Offline: the server can’t be reached"
        case .error(let m): return "Error: \(m)"
        case .needsLogin: return "Log in again"
        }
    }

    private func saveServer() {
        testing = true
        serverMessage = nil
        Task {
            let problem = await app.updateServerURL(serverText)
            serverOK = problem == nil
            serverMessage = problem ?? "Connected"
            if problem == nil { serverText = app.serverURLString }
            testing = false
        }
    }
}

/// Personal API tokens for AI agents (Claude Code, Claude Desktop) and the setup snippets.
struct AIAccessView: View {
    @Environment(AppModel.self) private var app
    @State private var tokens: [APIToken] = []
    @State private var loading = false
    @State private var error: String?
    @State private var newName = ""
    @State private var created: CreatedAPIToken?
    @State private var revoking: APIToken?
    @State private var connecting = false

    private var server: String { app.serverURLString.isEmpty ? "http://your-server:8800" : app.serverURLString }
    private var tokenText: String { created?.token ?? "<your-token>" }

    var body: some View {
        Form {
            Section {
                Text("Give an AI agent access to your notes through MCP. It can search, read and edit every page; its edits sync to all your devices like any other change.")
                    .font(.callout).foregroundStyle(.secondary)
                if !app.isLoggedIn {
                    Label("Log in to manage tokens.", systemImage: "person.crop.circle.badge.exclamationmark").foregroundStyle(.secondary)
                }
            }
            Section("Personal API tokens") {
                if tokens.isEmpty && !loading {
                    Text("No tokens yet.").foregroundStyle(.secondary)
                }
                ForEach(tokens) { t in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name)
                            Text(detail(t)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) { revoking = t }
                    }
                }
                HStack {
                    TextField("Token name", text: $newName, prompt: Text("e.g. Claude on Mac"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(create)
                    Button("Create token", action: create)
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || !app.isLoggedIn)
                    if loading { ProgressView().controlSize(.small) }
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout) }
                if let c = created {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Copy this token now. It is shown only once.", systemImage: "key.fill").font(.callout.weight(.semibold))
                        HStack {
                            Text(c.token).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                            Spacer()
                            Button("Copy") { copy(c.token) }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.12)))
                        Button { connecting = true } label: {
                            Label("Connect Claude Code on this Mac", systemImage: "terminal")
                        }
                        .help("Runs `claude mcp add` for you, so Claude Code can use your notes")
                    }
                }
            }
            Section("Claude Code") {
                snippet("claude mcp add --transport http notessync \(server)/mcp --header \"Authorization: Bearer \(tokenText)\"")
            }
            Section("Claude Desktop") {
                Text("Claude Desktop talks to remote servers through a small bridge. Add this to claude_desktop_config.json (Settings → Developer → Edit Config).")
                    .font(.caption).foregroundStyle(.secondary)
                snippet(desktopJSON)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
        .sheet(isPresented: $connecting) {
            if let c = created {
                ConnectClaudeSheet(serverURL: server, token: c.token) { connecting = false }
            }
        }
        .confirmationDialog("Revoke “\(revoking?.name ?? "")”?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { if let t = revoking { revoke(t) } }
        } message: { Text("Anything using this token stops working immediately.") }
    }

    private var desktopJSON: String {
        """
        {
          "mcpServers": {
            "notessync": {
              "command": "npx",
              "args": ["-y", "mcp-remote", "\(server)/mcp", "--allow-http", "--header", "Authorization:${NOTESSYNC_AUTH}"],
              "env": { "NOTESSYNC_AUTH": "Bearer \(tokenText)" }
            }
          }
        }
        """
    }

    private func snippet(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { copy(text) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: Theme.codeBackground)))
    }

    private func detail(_ t: APIToken) -> String {
        var s = "Created " + (t.createdAt?.date.formatted(date: .abbreviated, time: .omitted) ?? "recently")
        s += t.lastUsedAt.map { " · last used " + $0.date.formatted(.relative(presentation: .named)) } ?? " · never used"
        return s
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func load() async {
        guard let api = app.api, app.isLoggedIn else { return }
        loading = true
        do { tokens = try await api.listTokens(); error = nil } catch { self.error = describe(error) }
        loading = false
    }

    private func create() {
        guard let api = app.api else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        loading = true
        Task {
            do {
                created = try await api.createToken(name: name)
                newName = ""
                tokens = try await api.listTokens()
                error = nil
            } catch { self.error = describe(error) }
            loading = false
        }
    }

    private func revoke(_ t: APIToken) {
        guard let api = app.api else { return }
        Task {
            do {
                try await api.deleteToken(id: t.id)
                tokens.removeAll { $0.id == t.id }
                if created?.id == t.id { created = nil }
            } catch { self.error = describe(error) }
        }
    }

    private func describe(_ e: Error) -> String {
        if let a = e as? APIError, a.isOffline { return "AI access needs a connection to your server." }
        return e.localizedDescription
    }
}
