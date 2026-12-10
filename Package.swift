// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LightscaleConnector",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "LightscaleConnector", targets: ["LightscaleConnector"])],
    targets: [
        .target(name: "ConnectorCore"),
        .executableTarget(name: "LightscaleConnector", dependencies: ["ConnectorCore"]),
        .testTarget(name: "ConnectorCoreTests", dependencies: ["ConnectorCore"])
    ]
)
