// swift-tools-version:6.0
// VilyaMac: native macOS 14+ menu-bar and dashboard companion app powered by the shared Apple-platform
// core (RingKit + RingDiaryCore). The iPhone app is the single Bluetooth collector; VilyaMac reads
// the iPhone's backups folder (or a local SQLite copy) read-only with live folder watching, Dark Mode,
// Daily Tags, Weekly Review, and Doctor Report export — with zero network code and zero Python.
import PackageDescription

let package = Package(
    name: "VilyaMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VilyaMacCore", targets: ["VilyaMacCore"]),
        .executable(name: "VilyaMac", targets: ["VilyaMac"]),
    ],
    dependencies: [
        .package(path: "../../ios/RingKit"),
        .package(path: "../../ios/RingDiaryCore"),
    ],
    targets: [
        .target(
            name: "VilyaMacCore",
            dependencies: [
                .product(name: "RingKit", package: "RingKit"),
                .product(name: "RingReport", package: "RingKit"),
                .product(name: "VilyaCLICore", package: "RingKit"),
                .product(name: "RingDiaryCore", package: "RingDiaryCore"),
            ]
        ),
        .executableTarget(
            name: "VilyaMac",
            dependencies: [
                "VilyaMacCore",
                .product(name: "RingKit", package: "RingKit"),
                .product(name: "RingReport", package: "RingKit"),
                .product(name: "RingDiaryCore", package: "RingDiaryCore"),
            ]
        ),
        .testTarget(
            name: "VilyaMacTests",
            dependencies: [
                "VilyaMacCore",
                .product(name: "RingKit", package: "RingKit"),
                .product(name: "VilyaCLICore", package: "RingKit"),
                .product(name: "RingDiaryCore", package: "RingDiaryCore"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
