// RingGuard: the one way to get bytes the sync engine may write. A `RingCommand` is encoded by
// RingProtocol (written from docs/PROTOCOL.md) and the bytes are then checked again by the guard.
// Source of truth: the iPhone plan's "The guard" ("No raw-bytes API ... a second check re-checks
// the encoded bytes"). This file builds no bytes itself.
import RingProtocol
import RingTime

/// A request that passed the guard: the bytes, where they go and how to write them. Only
/// `PacketGuard.prepare(_:context:)` makes these, so the sync engine's write call can take a
/// `GuardedWrite` and nothing else.
public struct GuardedWrite: Hashable, Sendable, CustomStringConvertible {
    /// The request these bytes encode.
    public let command: RingCommand
    /// `.uartWrite` or `.v2Write`.
    public let characteristic: RingCharacteristic
    /// The guard's name for the same characteristic (its full UUID is `target.uuidString`).
    public let target: GuardCharacteristic
    public let bytes: [UInt8]
    /// Without response for the UART write, with response for the V2 write (docs/PROTOCOL.md §1).
    public let writeKind: WriteKind

    init(command: RingCommand, characteristic: RingCharacteristic, target: GuardCharacteristic, bytes: [UInt8],
         writeKind: WriteKind) {
        self.command = command
        self.characteristic = characteristic
        self.target = target
        self.bytes = bytes
        self.writeKind = writeKind
    }

    public var description: String { "\(characteristic.rawValue) \(RingHex.string(bytes))" }
}

extension PacketGuard {
    /// Encodes `command` (RingProtocol) and checks the bytes with the guard in `context`.
    /// Throws `RingProtocolError` for an argument PROTOCOL.md does not allow, or the `GuardRefusal`.
    public static func prepare(_ command: RingCommand, context: GuardContext) throws -> GuardedWrite {
        let encoded = try command.encoded()
        let target: GuardCharacteristic
        switch encoded.characteristic {
        case .uartWrite: target = .uartWrite
        case .v2Write: target = .v2Write
        default:
            throw GuardRefusal(.characteristic, "only the UART write and the V2 write may be written")
        }
        // Both modules spell the UUIDs out from docs/PROTOCOL.md §1; they must name the same one.
        guard encoded.characteristic.matches(uuidString: target.uuidString),
              let writeKind = encoded.characteristic.writeKind else {
            throw GuardRefusal(.characteristic, "the encoder and the guard disagree on the characteristic")
        }
        try check(encoded.bytes, on: target, context: context)
        return GuardedWrite(command: command, characteristic: encoded.characteristic, target: target,
                            bytes: encoded.bytes, writeKind: writeKind)
    }

    /// The verdict on `command` in `context`, without throwing: `.allow`, or why it is refused.
    /// An argument the encoder refuses comes back as a `.payloadShape` refusal.
    public static func verdict(_ command: RingCommand, context: GuardContext) -> GuardVerdict {
        do {
            _ = try prepare(command, context: context)
            return .allow
        } catch let refusal as GuardRefusal {
            return .refuse(refusal)
        } catch {
            return .refuse(GuardRefusal(.payloadShape, "the request cannot be encoded: \(error)"))
        }
    }
}
