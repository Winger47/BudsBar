// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BudsBar",
    platforms: [.macOS(.v13)],
    targets: [
        // Pure protocol logic: no Bluetooth, no UI. Compiles anywhere, so it is easy to test.
        .target(name: "BudsCore"),
        // Everything that touches IOBluetooth.
        .target(name: "BudsLink", dependencies: ["BudsCore"],
                linkerSettings: [.linkedFramework("IOBluetooth")]),
        .executableTarget(name: "budsctl", dependencies: ["BudsCore", "BudsLink"]),
        .executableTarget(name: "BudsBar", dependencies: ["BudsCore", "BudsLink"]),
    ]
)
