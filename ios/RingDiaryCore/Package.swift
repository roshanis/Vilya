// swift-tools-version:6.0
// The part of Ring Diary that has no screens: reading today.json, the app's refresh date, and
// the wording. Tested with `swift test` on Linux and macOS (see .github/workflows/ci.yml).
import PackageDescription

let package = Package(
    name: "RingDiaryCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "RingDiaryCore", targets: ["RingDiaryCore"]),
    ],
    targets: [
        .target(name: "RingDiaryCore"),
        .testTarget(name: "RingDiaryCoreTests", dependencies: ["RingDiaryCore"], exclude: ["Fixtures"]),
    ],
    swiftLanguageModes: [.v5]
)
