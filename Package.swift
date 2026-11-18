// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Diptych",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Diptych", targets: ["Diptych"]),
    ],
    targets: [
        .target(name: "DiptychCore"),
        .executableTarget(name: "Diptych", dependencies: ["DiptychCore"]),
        .testTarget(name: "DiptychCoreTests", dependencies: ["DiptychCore"]),
    ]
)
