// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIBackup",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Packages/BackupKit")],
    targets: [
        .executableTarget(name: "AIBackup", dependencies: [
            .product(name: "BackupCore", package: "BackupKit"),
            .product(name: "ClaudeCodeProvider", package: "BackupKit"),
            .product(name: "CodexProvider", package: "BackupKit"),
            .product(name: "CursorProvider", package: "BackupKit"),
            .product(name: "AntigravityProvider", package: "BackupKit")
        ], path: "App", exclude: ["Info.plist", "AIBackup.entitlements", "Resources"])
    ]
)
