// swift-tools-version:5.9
import PackageDescription

// XDMCore, the native-messaging host and the CLI build on macOS and Linux so the engine can be
// tested anywhere. The app and the JavaScriptCore helper are macOS only.
var products: [Product] = [
    .library(name: "XDMCore", targets: ["XDMCore"]),
    .executable(name: "xdm", targets: ["xdm-cli"]),
    .executable(name: "xdm-host", targets: ["xdm-host"]),
]

var targets: [Target] = [
    .systemLibrary(name: "CCurl", providers: [.apt(["libcurl4-openssl-dev"])]),
    .target(name: "XDMCore", dependencies: ["CCurl"]),
    .executableTarget(name: "xdm-cli", dependencies: ["XDMCore"]),
    .executableTarget(name: "xdm-host"),
    .testTarget(name: "XDMCoreTests", dependencies: ["XDMCore"], resources: [.copy("Fixtures")]),
]

#if os(macOS)
products += [
    .executable(name: "XDMApp", targets: ["XDMApp"]),
    .executable(name: "xdm-js", targets: ["xdm-js"]),
]
targets += [
    .executableTarget(name: "XDMApp", dependencies: ["XDMCore"]),
    .executableTarget(name: "xdm-js"),
]
#endif

let package = Package(
    name: "xdm",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
