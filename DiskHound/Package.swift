// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Vault's socket client: the sibling checkout when there is one, else the public repo.
let local = FileManager.default.fileExists(atPath: Context.packageDirectory + "/../shared/Socket/Package.swift")

let package = Package(
    name: "DiskHound",
    platforms: [.macOS(.v14)],
    dependencies: [
        local ? .package(path: "../shared/Socket")
              : .package(url: "https://github.com/stephenmolnar/vault.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "DiskHound",
            dependencies: [.product(name: "Socket", package: local ? "Socket" : "vault")],
            path: "Sources/DiskHound",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreServices"),
            ]
        )
    ]
)
