// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Harness",
    platforms: [.macOS(.v14)],
    dependencies: [
        // The terminal engine behind the Terminal panel (MIT).
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(name: "Harness", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]),
        // A tiny bridge the models' tools launch: it passes their tool calls to Harness's browser and terminal.
        .executableTarget(name: "HarnessTools"),
    ]
)
