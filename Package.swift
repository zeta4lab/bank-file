// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BankFile",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BankFileCore", targets: ["BankFileCore"]),
        .library(name: "BankFileCLICore", targets: ["BankFileCLICore"]),
        .executable(name: "BankFile", targets: ["BankFile"]),
        .executable(name: "bank-file-cli", targets: ["bank-file-cli"]),
    ],
    targets: [
        .target(
            name: "BankFileCore",
            path: "Sources/BankFileCore",
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .target(
            name: "BankFileCLICore",
            dependencies: ["BankFileCore"],
            path: "Sources/BankFileCLICore"
        ),
        .executableTarget(
            name: "BankFile",
            dependencies: ["BankFileCore"],
            path: "Sources/BankFile"
        ),
        .executableTarget(
            name: "bank-file-cli",
            dependencies: ["BankFileCLICore", "BankFileCore"],
            path: "Sources/bank-file-cli"
        ),
        .testTarget(
            name: "BankFileTests",
            dependencies: ["BankFileCore", "BankFileCLICore"],
            path: "Tests/BankFileTests"
        ),
    ]
)
