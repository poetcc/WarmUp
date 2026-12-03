// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "WarmUp",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "WarmUp", targets: ["WarmUp"])],
    targets: [
        .target(name: "WarmCore", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit"), .linkedLibrary("IOReport")]),
        .executableTarget(name: "WarmUp", dependencies: ["WarmCore"], linkerSettings: [.linkedFramework("Metal"), .linkedFramework("IOKit")]),
        .testTarget(name: "WarmUpTests", dependencies: ["WarmUp"])
    ]
)
