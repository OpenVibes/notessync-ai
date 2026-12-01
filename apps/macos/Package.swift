// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "NotesSync",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NotesSyncCore", targets: ["NotesSyncCore"]),
        .executable(name: "NotesSync", targets: ["NotesSync"]),
    ],
    targets: [
        // Models, Markdown parser/serializer, SQLite store, API client, sync engine. No UI.
        .target(
            name: "NotesSyncCore",
            path: "Sources/NotesSyncCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The SwiftUI / AppKit app.
        .executableTarget(
            name: "NotesSync",
            dependencies: ["NotesSyncCore"],
            path: "Sources/NotesSync"
        ),
        .testTarget(
            name: "NotesSyncCoreTests",
            dependencies: ["NotesSyncCore"],
            path: "Tests/NotesSyncCoreTests"
        ),
    ]
)
