// swift-tools-version: 6.0
import PackageDescription

#if os(macOS)
let package = Package(
    name: "BackupKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BackupCore", targets: ["BackupCore"]),
        .library(name: "ClaudeCodeProvider", targets: ["ClaudeCodeProvider"]),
        .library(name: "CodexProvider", targets: ["CodexProvider"]),
        .library(name: "CursorProvider", targets: ["CursorProvider"]),
        .library(name: "AntigravityProvider", targets: ["AntigravityProvider"])
    ],
    dependencies: [
        .package(url: "https://github.com/meta/zstd.git", exact: "1.6.0")
    ],
    targets: [
        .target(name: "BackupCore"),
        .target(name: "ClaudeCodeProvider", dependencies: ["BackupCore"]),
        .target(name: "CodexProvider", dependencies: ["BackupCore", .product(name: "libzstd", package: "zstd")]),
        .target(name: "CursorProvider", dependencies: ["BackupCore"]),
        .target(name: "AntigravityProvider", dependencies: ["BackupCore"]),
        .testTarget(name: "AntigravityProviderTests", dependencies: ["AntigravityProvider", "BackupCore"]),
        .testTarget(name: "BackupCoreTests", dependencies: ["BackupCore"]),
        .testTarget(name: "ClaudeCodeProviderTests", dependencies: ["ClaudeCodeProvider", "BackupCore"]),
        .testTarget(name: "CodexProviderTests", dependencies: [
            "CodexProvider", "BackupCore", .product(name: "libzstd", package: "zstd")
        ]),
        .testTarget(name: "CursorProviderTests", dependencies: ["CursorProvider", "BackupCore"],
                    resources: [.copy("Fixtures")])
    ]
)
#else
// The recovery tool needs no Apple Archive, app permissions or provider code.
let package = Package(
    name: "BackupKit",
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", exact: "4.3.1")],
    targets: [
        .systemLibrary(name: "SQLite3", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "BackupCore", dependencies: [
            "SQLite3", .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "CryptoExtras", package: "swift-crypto")
        ], exclude: [
            "ArchiveReader.swift", "ArchiveWriter.swift", "BackupSchedule.swift", "Provider.swift",
            "Registry.swift", "SQLiteHistory.swift", "Selection.swift", "SnapshotReader.swift"
        ])
    ]
)
#endif

package.products.append(.executable(name: "vault-reader", targets: ["VaultReader"]))
package.targets.append(.executableTarget(name: "VaultReader", dependencies: ["BackupCore"]))
package.targets.append(.testTarget(name: "VaultReaderTests", dependencies: ["BackupCore", "VaultReader"],
                                   resources: [.copy("Fixtures")]))
