// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "CutGoodDownloads", platforms: [.macOS(.v14)],
    products: [.library(name: "CutGoodDownloads", targets: ["CutGoodDownloads"])],
    targets: [.target(name: "CutGoodDownloads"), .testTarget(name: "CutGoodDownloadsTests", dependencies: ["CutGoodDownloads"])],
    swiftLanguageModes: [.v5]
)
