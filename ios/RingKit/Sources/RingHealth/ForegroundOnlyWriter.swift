/// The app supplies live checks for foreground and unlock (mayCall), those plus the main
/// export switch (mayWrite), and each independent Sleep or Steps switch (isKindEnabled).
/// A call already handed to the underlying writer can finish.
public struct ForegroundOnlyWriter: HealthWriting {
    struct NotInForeground: Error {}
    struct KindDisabled: Error {}

    private let base: any HealthWriting
    private let mayCall: @Sendable () async -> Bool
    private let mayWrite: @Sendable () async -> Bool
    private let isKindEnabled: @Sendable (HealthKind) -> Bool

    public init(base: any HealthWriting, mayCall: @escaping @Sendable () async -> Bool,
                mayWrite: @escaping @Sendable () async -> Bool,
                isKindEnabled: @escaping @Sendable (HealthKind) -> Bool) {
        self.base = base
        self.mayCall = mayCall
        self.mayWrite = mayWrite
        self.isKindEnabled = isKindEnabled
    }

    /// Explicit Remove can take back both kinds with Health's permission, even after sending is off.
    /// This copy can only remove. The original writer still honours both export switches.
    public var forRemoval: Self {
        Self(base: base, mayCall: mayCall, mayWrite: { false }, isKindEnabled: { _ in true })
    }

    public func status(_ kind: HealthKind) -> HealthShareStatus {
        guard isKindEnabled(kind) else { return .refused }
        return base.status(kind)
    }

    // Check each switch after mayWrite returns. It can change while waiting for the main actor.
    public func save(_ samples: [HealthSample]) async throws {
        guard await mayWrite() else { throw NotInForeground() }
        guard Set(samples.map(\.kind)).allSatisfy(isKindEnabled) else { throw KindDisabled() }
        try await base.save(samples)
    }

    public func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {
        guard await mayWrite() else { throw NotInForeground() }
        guard isKindEnabled(kind) else { throw KindDisabled() }
        return try await base.delete(syncIDs: syncIDs, kind: kind)
    }

    public func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {
        guard await mayCall() else { throw NotInForeground() }
        return try await base.deleteAllFromThisApp(kind, knownIDs: knownIDs)
    }
}
