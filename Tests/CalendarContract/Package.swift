// swift-tools-version: 6.0
import PackageDescription

// run.py stages the unmodified production sources with a memory-only Keychain double.
let package = Package(
    name: "CalendarContract",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "CalendarContract", path: "Sources"),
        .testTarget(name: "CalendarContractTests", dependencies: ["CalendarContract"], path: "Tests"),
    ]
)
