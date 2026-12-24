// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v26)],
    targets: [.executableTarget(name: "Perch", swiftSettings: [.swiftLanguageMode(.v5)])]
)
