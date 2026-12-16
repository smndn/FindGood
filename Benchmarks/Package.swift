// swift-tools-version: 6.0
// FindGood's performance bench (docs/PERFORMANCE.md): synthetic libraries only, never a real drive.
//
// Builds against this checkout's FindGood by default. `FINDGOOD_PACKAGE=/path/to/FindGood` builds it against
// another copy (a baseline export of an older commit, for before/after numbers). `FINDGOOD_BENCH_NEW=1` turns on the
// parts that need the incremental index (they don't compile against a baseline from before it), and
// `FINDGOOD_BENCH_LAZY=1` the parts that need lazy details and the incremental catalog.
import PackageDescription
import Foundation

let env = ProcessInfo.processInfo.environment
let findgood = env["FINDGOOD_PACKAGE"] ?? ".."
let core = URL(fileURLWithPath: findgood, relativeTo: URL(fileURLWithPath: #filePath).deletingLastPathComponent())
    .appendingPathComponent("Packages/CutGoodCore").standardizedFileURL.path
let newOnly: [SwiftSetting] = (env["FINDGOOD_BENCH_NEW"] == "1" ? [.define("FG_NEW")] : [])
    + (env["FINDGOOD_BENCH_LAZY"] == "1" ? [.define("FG_LAZY")] : [])

let package = Package(
    name: "FindGoodBench",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(path: findgood),
        .package(path: core),
    ],
    targets: [
        .executableTarget(name: "findgood-bench",
                          dependencies: [.product(name: "FindGoodKit", package: "findgood"),
                                         .product(name: "CutGoodCore", package: "CutGoodCore")],
                          swiftSettings: [.swiftLanguageMode(.v5)] + newOnly),
    ]
)
