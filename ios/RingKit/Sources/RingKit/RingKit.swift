// RingKit: the umbrella module. `import RingKit` gives the app every module in `RingKitModules.names`;
// RingSync and RingHealth are separate products.
// Source of truth: each module's own (see ios/RingKit/README.md).
@_exported import RingDecode
@_exported import RingGuard
@_exported import RingIngest
@_exported import RingProtocol
@_exported import RingScores
@_exported import RingStore
@_exported import RingTime

public enum RingKitModules {
    /// The modules this umbrella re-exports, in dependency order.
    public static let names = [
        "RingTime", "RingProtocol", "RingGuard", "RingDecode", "RingStore", "RingIngest", "RingScores",
    ]
}
