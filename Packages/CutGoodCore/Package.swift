// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "CutGoodCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "CutGoodCore", targets: ["CutGoodCore"])],
    targets: [.target(name: "CutGoodCore"), .testTarget(name: "CutGoodCoreTests", dependencies: ["CutGoodCore"])],
    swiftLanguageModes: [.v5]
)
