// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Spike", targets: [
    .target(name: "CWslc"),
    .executableTarget(name: "Spike", dependencies: ["CWslc"], linkerSettings: [.unsafeFlags(["-L\(Context.packageDirectory)/Sources/CWslc/sdk/lib"])]),
], swiftLanguageModes: [.v6])
