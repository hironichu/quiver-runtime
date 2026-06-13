// swift-tools-version: 6.2

import PackageDescription

let useLocalDeps = Context.environment["SWIFTCI_USE_LOCAL_DEPS"] != nil
let localDependencyPrefix = "../.."

func nioDependencies() -> [Package.Dependency] {
    if useLocalDeps {
        return [
            .package(path: "\(localDependencyPrefix)/swift-nio"),
        ]
    } else {
        return [
            .package(url: "https://github.com/apple/swift-nio.git", from: "2.101.0"),
        ]
    }
}

let package = Package(
    name: "quiver-runtime",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2),
    ],
    products: [
        .library(name: "QuiverRuntime", targets: ["QuiverRuntime"]),
        .library(name: "QuiverRuntimeCore", targets: ["QuiverRuntimeCore"]),
        .library(name: "QuiverRuntimeTesting", targets: ["QuiverRuntimeTesting"]),
    ],
    dependencies: nioDependencies(),
    targets: [
        .target(
            name: "_QuiverRuntimeCSyscall",
            path: "Sources/_QuiverRuntimeCSyscall"
        ),
        .target(
            name: "QuiverRuntimeCore",
            path: "Sources/QuiverRuntimeCore"
        ),
        .target(
            name: "QuiverRuntime",
            dependencies: ["QuiverRuntimeCore", "_QuiverRuntimeCSyscall"],
            path: "Sources/QuiverRuntime"
        ),
        .target(
            name: "QuiverRuntimeTesting",
            dependencies: ["QuiverRuntimeCore"],
            path: "Sources/QuiverRuntimeTesting"
        ),
        .executableTarget(
            name: "QuiverRuntimeBenchmarks",
            dependencies: [
                "QuiverRuntime",
                "QuiverRuntimeCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            path: "Benchmarks/QuiverRuntimeBenchmarks"
        ),
        .testTarget(
            name: "QuiverRuntimeTests",
            dependencies: [
                "QuiverRuntime",
                "QuiverRuntimeCore",
                "QuiverRuntimeTesting",
            ],
            path: "Tests/QuiverRuntimeTests"
        ),
    ]
)
