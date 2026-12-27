// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RenewalDesk", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "NativeSupport", linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "RenewCore",dependencies: ["NativeSupport"]),
        .executableTarget(name: "RenewMenu", dependencies: ["RenewCore"]),
        .executableTarget(name: "RenewWorker", dependencies: ["RenewCore"]),
        .executableTarget(name: "RenewalDesk", dependencies: ["RenewCore"]),
        .testTarget(name: "RenewCoreTests", dependencies: ["RenewCore"])
    ]
)
