import AppKit
import SwiftUI
import NotesSyncCore

/// "Connect Claude Code on this Mac": registers the NotesSync MCP server with the `claude` CLI, user scope.
/// The token is only ever passed as a process argument (no shell, so nothing lands in shell history) and is
/// replaced by `<token>` in everything shown or logged.
enum ClaudeCodeConnector {
    struct Outcome: Equatable {
        var ok: Bool
        var log: String
    }

    // MARK: Running

    private struct RunResult { var status: Int32; var output: String }

    private static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let environment { p.environment = environment }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return RunResult(status: -1, output: "Could not start \(executable): \(error.localizedDescription)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return RunResult(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// Where `claude` lives: the login shell's PATH first, then the usual install folders.
    private static func locateClaude() -> (path: String, environment: [String: String])? {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let shellPath = run("/bin/zsh", ["-lc", "echo $PATH"]).output.split(separator: "\n").last.map(String.init) ?? ""
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.npm-global/bin"]
        env["PATH"] = ([shellPath, env["PATH"] ?? ""] + extra).filter { !$0.isEmpty }.joined(separator: ":")

        let which = run("/bin/zsh", ["-lc", "/usr/bin/env which claude"])
        let found = which.output.split(separator: "\n").map(String.init).last { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
        if which.status == 0, let found { return (found, env) }
        for candidate in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"] {
            if FileManager.default.isExecutableFile(atPath: candidate) { return (candidate, env) }
        }
        return nil
    }

    /// Runs on a background thread; never touches the UI.
    static func connect(serverURL: String, token: String) async -> Outcome {
        await Task.detached(priority: .userInitiated) { () -> Outcome in
            var log: [String] = []
            func note(_ s: String) { log.append(ClaudeCodeCommand.redact(s, token: token)) }

            guard let (claude, env) = locateClaude() else {
                note("Could not find the `claude` command.")
                note("Install Claude Code (https://claude.com/claude-code), then try again, or copy the command shown in Settings.")
                return Outcome(ok: false, log: log.joined(separator: "\n"))
            }
            note("Using \(claude)")

            let existing = run(claude, ClaudeCodeCommand.getArguments, environment: env)
            if existing.status == 0 {
                note("An entry named notessync already exists: replacing it.")
                let removed = run(claude, ClaudeCodeCommand.removeArguments, environment: env)
                note("$ claude mcp remove --scope user notessync")
                if !removed.output.isEmpty { note(removed.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }

            note("$ " + ClaudeCodeCommand.displayCommand(serverURL: serverURL))
            let added = run(claude, ClaudeCodeCommand.addArguments(serverURL: serverURL, token: token), environment: env)
            if !added.output.isEmpty { note(added.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if added.status == 0 {
                note("Done. Start a new Claude Code session and run /mcp to see the notessync tools.")
            } else {
                note("claude exited with status \(added.status).")
            }
            return Outcome(ok: added.status == 0, log: log.joined(separator: "\n"))
        }.value
    }
}

/// Sheet that runs the connection and shows what happened.
struct ConnectClaudeSheet: View {
    let serverURL: String
    let token: String
    let dismiss: () -> Void
    @State private var outcome: ClaudeCodeConnector.Outcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Group {
                    if let outcome {
                        Image(systemName: outcome.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(outcome.ok ? .green : .red)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.system(size: 20))
                Text(outcome == nil ? "Connecting Claude Code…" : (outcome!.ok ? "Claude Code is connected" : "Could not connect Claude Code"))
                    .font(.headline)
            }
            ScrollView {
                Text(outcome?.log ?? "Looking for the claude command…")
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 170)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Theme.codeBackground)))
            HStack {
                if let outcome, !outcome.ok {
                    Button("Try again") { Task { await run() } }
                }
                Spacer()
                Button("Done", action: dismiss).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await run() }
    }

    private func run() async {
        outcome = nil
        outcome = await ClaudeCodeConnector.connect(serverURL: serverURL, token: token)
    }
}
