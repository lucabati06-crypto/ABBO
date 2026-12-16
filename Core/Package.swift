// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ABBOCore",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ABBOCore", targets: ["ABBOCore"])
    ],
    targets: [
        .target(name: "ABBOCore"),
        .testTarget(name: "ABBOCoreTests", dependencies: ["ABBOCore"])
    ]
)
