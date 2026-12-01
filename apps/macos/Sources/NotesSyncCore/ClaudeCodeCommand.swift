import Foundation

/// The `claude mcp` calls behind Settings > AI access > "Connect Claude Code on this Mac". Only the
/// argument lists and the token redaction live here (so they can be tested without running anything);
/// the app runs them with `Process`, passing the token as an argument and never through a shell.
public enum ClaudeCodeCommand {
    public static let serverName = "notessync"

    public static func mcpURL(_ serverURL: String) -> String {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s + "/mcp"
    }

    /// `claude mcp add --scope user --transport http notessync <server>/mcp --header "Authorization: Bearer <token>"`
    public static func addArguments(serverURL: String, token: String) -> [String] {
        ["mcp", "add", "--scope", "user", "--transport", "http", serverName, mcpURL(serverURL), "--header", "Authorization: Bearer \(token)"]
    }

    /// `claude mcp remove --scope user notessync`
    public static let removeArguments = ["mcp", "remove", "--scope", "user", serverName]

    /// `claude mcp get notessync`: exits 0 when the entry exists.
    public static let getArguments = ["mcp", "get", serverName]

    /// What may be shown or logged: the token replaced by `<token>`.
    public static func redact(_ text: String, token: String) -> String {
        token.isEmpty ? text : text.replacingOccurrences(of: token, with: "<token>")
    }

    /// The command as shown to the user (never with the real token).
    public static func displayCommand(serverURL: String) -> String {
        "claude mcp add --scope user --transport http \(serverName) \(mcpURL(serverURL)) --header \"Authorization: Bearer <token>\""
    }
}
