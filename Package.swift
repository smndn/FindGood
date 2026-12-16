// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "FindGood",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "findgood", targets: ["FindGoodCLI"]),
        .executable(name: "FindGoodApp", targets: ["FindGoodApp"]),
        .library(name: "FindGoodKit", targets: ["FindGoodKit"])
    ],
    dependencies: [.package(path: "Packages/CutGoodShots"), .package(path: "Packages/CutGoodDownloads"), .package(path: "Packages/CutGoodCore"), .package(url: "https://github.com/clerk/clerk-ios", from: "1.5.5")],
    targets: [
        .target(name: "FindGoodKit", dependencies: [.product(name: "CutGoodShots", package: "CutGoodShots"), .product(name: "CutGoodDownloads", package: "CutGoodDownloads"), .product(name: "CutGoodCore", package: "CutGoodCore")],
                linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "FindGoodCLI", dependencies: ["FindGoodKit"]),
        // Sparkle is embedded in FindGood.app/Contents/Frameworks by scripts/make-app.sh; `swift run` finds it beside the binary.
        // ClerkKit: the optional Good Junk sign-in, only to take hunts from CutGood.
        .executableTarget(name: "FindGoodApp", dependencies: ["FindGoodKit", "Sparkle", .product(name: "ClerkKit", package: "clerk-ios")], resources: [.process("Resources")],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // Gitignored; scripts/fetch-sparkle.sh puts the same checksum-verified release CutGood for Mac uses there.
        .binaryTarget(name: "Sparkle", path: "Vendor/Sparkle.xcframework"),
        .testTarget(name: "FindGoodKitTests", dependencies: ["FindGoodKit"]),
        .testTarget(name: "FindGoodAppTests", dependencies: ["FindGoodApp", "FindGoodKit"])
    ],
    swiftLanguageModes: [.v5]
)
