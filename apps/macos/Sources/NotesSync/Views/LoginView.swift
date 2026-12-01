import SwiftUI
import NotesSyncCore

/// First-run sheet (and "session expired" re-login). Notes stay on the Mac either way.
struct LoginView: View {
    @Environment(AppModel.self) private var app
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?
    enum Field { case server, username, password }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                Text("NotesSync AI").font(.system(size: 24, weight: .bold))
                Text(app.sessionExpired
                     ? "Your session has expired. Log in again to keep syncing. Your notes on this Mac are safe."
                     : "Your notes, offline-first, with AI. Connect to your server to sync.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 28).padding(.bottom, 18).padding(.horizontal, 30)

            VStack(alignment: .leading, spacing: 12) {
                field("Server", prompt: "http://your-server:8800", text: $server, focus: .server)
                    .textContentType(.URL)
                field("Username", prompt: "username", text: $username, focus: .username)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Password").font(.caption).foregroundStyle(.secondary)
                    SecureField("password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .password)
                        .onSubmit { submit(register: false) }
                }
                if let old = app.store.username, !old.isEmpty, app.store.pageCount() > 0 {
                    Text("This Mac has notes from “\(old)”. Logging in as a different user removes them from this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 30)

            HStack(spacing: 10) {
                Button("Create account") { submit(register: true) }
                    .disabled(!canSubmit)
                Button { submit(register: false) } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().controlSize(.small) }
                        Text("Log in")
                    }
                    .frame(minWidth: 70)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
            .padding(24)
        }
        .frame(width: 420)
        .onAppear {
            server = app.serverURLString
            username = app.knownUsername
            focus = server.isEmpty ? .server : (username.isEmpty ? .username : .password)
        }
    }

    private var canSubmit: Bool {
        !busy && !server.trimmingCharacters(in: .whitespaces).isEmpty && !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    private func field(_ label: String, prompt: String, text: Binding<String>, focus f: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: f)
                .autocorrectionDisabled()
                .onSubmit { focus = f == .server ? .username : .password }
        }
    }

    private func submit(register: Bool) {
        guard canSubmit else { return }
        busy = true
        error = nil
        let (s, u, p) = (server, username, password)
        Task {
            do {
                try await app.authenticate(serverURL: s, username: u, password: p, register: register)
                password = ""
            } catch let e as APIError {
                error = e.localizedDescription
                if e.isOffline { error = "Can’t reach \(s). Check the address and that you’re on the same network (Tailscale)." }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
