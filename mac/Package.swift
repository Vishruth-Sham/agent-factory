// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AgentFactory",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AgentFactory", targets: ["AgentFactory"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .target(name: "AgentFactoryCore", path: "Sources/AgentFactoryCore"),
        .executableTarget(
            name: "AgentFactory",
            dependencies: ["AgentFactoryCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/AgentFactory"
        ),
        .executableTarget(
            name: "TermCheck",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/TermCheck"
        ),
        .testTarget(
            name: "AgentFactoryCoreTests",
            dependencies: ["AgentFactoryCore"],
            path: "Tests/AgentFactoryCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
