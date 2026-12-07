// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "WarmUp",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "WarmUp", targets: ["WarmUp"])],
    targets: [
        .target(name: "WarmCore", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit"), .linkedLibrary("IOReport")]),
        .executableTarget(
            name: "WarmUp",
            dependencies: ["WarmCore", "Sparkle"],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("IOKit"),
                .linkedFramework("DiskArbitration"),
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
        ),
        .testTarget(name: "WarmUpTests", dependencies: ["WarmUp"])
    ]
)
