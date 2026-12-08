// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PasteVault",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PasteVault", targets: ["PasteVault"])
    ],
    targets: [
        .executableTarget(
            name: "PasteVault",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
