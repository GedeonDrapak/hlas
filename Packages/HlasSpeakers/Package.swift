// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HlasSpeakers",
    platforms: [.macOS(.v15)],
    products: [.library(name: "HlasSpeakers", targets: ["HlasSpeakers"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: [])
    ],
    targets: [.target(name: "HlasSpeakers", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])]
)
