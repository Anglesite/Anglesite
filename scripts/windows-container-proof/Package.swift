// swift-tools-version: 6.2
// Windows only. See README.md in this folder.
import PackageDescription

let package = Package(
    name: "windows-container-proof",
    targets: [
        .target(name: "CWslc"),
        .executableTarget(name: "container-proof", dependencies: ["CWslc"], path: "Sources/ContainerProof"),
    ]
)
