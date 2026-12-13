// swift-tools-version:6.0
// The Apple on-device note trial: runs the 30 made-up mornings of RingKit's golden file through Apple's
// on-device model on this Mac, checks each reply with the phone's own checks, and prints counts only.
// macOS 26 or later with Apple Intelligence. Run from the repository root:
//     swift run --package-path tools/apple-note-trial -c release AppleNoteTrial
// Nothing is sent anywhere: the model runs on this Mac. No real data is read.
import PackageDescription

let package = Package(
    name: "AppleNoteTrial",
    platforms: [.macOS("26.0")],   // the string form: .v26 needs tools version 6.2
    dependencies: [.package(path: "../../ios/RingKit")],
    targets: [
        .executableTarget(name: "AppleNoteTrial", dependencies: [.product(name: "RingKit", package: "RingKit")]),
    ],
    swiftLanguageModes: [.v5]
)
