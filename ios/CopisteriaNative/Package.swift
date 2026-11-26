// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CopisteriaNative",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "CopisteriaNative", targets: ["CopisteriaNative"]),
        .executable(name: "copisteria-smoke", targets: ["copisteria-smoke"]),
        .executable(name: "copisteria-scan", targets: ["copisteria-scan"]),
        .executable(name: "copisteria-engrave", targets: ["copisteria-engrave"]),
    ],
    targets: [
        .target(name: "CopisteriaNative"),
        .executableTarget(name: "copisteria-smoke", dependencies: ["CopisteriaNative"]),
        .executableTarget(name: "copisteria-scan", dependencies: ["CopisteriaNative"]),
        .executableTarget(name: "copisteria-engrave", dependencies: ["CopisteriaNative"]),
        .testTarget(name: "CopisteriaNativeTests", dependencies: ["CopisteriaNative"]),
    ]
)
