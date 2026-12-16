// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "CutGoodShots", platforms: [.macOS("26.0")],
    products: [.library(name: "CutGoodShots", targets: ["CutGoodShots"])],
    dependencies: [.package(path: "../CutGoodCore"), .package(path: "../CutGoodDownloads")],
    targets: [.target(name: "CutGoodShots", dependencies: ["CutGoodCore", "CutGoodDownloads"]),
              .testTarget(name: "CutGoodShotsTests", dependencies: ["CutGoodShots"])], swiftLanguageModes: [.v5])
