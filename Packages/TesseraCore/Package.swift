// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TesseraCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TesseraCore", targets: ["TesseraCore"]),
        .library(name: "TesseraIPC", targets: ["TesseraIPC"]),
        .executable(name: "tessera", targets: ["TesseraCLI"]),
    ],
    targets: [
        // Commands, their wire format and the local socket: all the CLI needs.
        .target(name: "TesseraIPC"),
        .target(name: "TesseraCore", dependencies: ["TesseraIPC"]),
        .executableTarget(name: "TesseraCLI", dependencies: ["TesseraIPC"]),
        .testTarget(name: "TesseraCoreTests", dependencies: ["TesseraCore", "TesseraIPC"], resources: [.copy("Fixtures")]),
    ]
)
