// RingProtocol: small replies and unsolicited packets.
// Source of truth: docs/PROTOCOL.md §5 (battery) and §8 (live readings, device events).
// History payloads (§6, §7) are decoded by RingDecode, not here.

/// The battery reply (§5): byte 1 the charge percent (0–100), byte 2 = 1 on the charger, 0 otherwise.
public struct BatteryStatus: Hashable, Sendable {
    public let percent: Int
    public let charging: Bool

    public init(percent: Int, charging: Bool) {
        self.percent = percent
        self.charging = charging
    }

    /// Nil for another id, an error reply, a percent above 100 or a charging byte other than 0 or 1.
    public init?(reply packet: RingPacket) {
        guard packet.id == RingCommandID.battery else { return nil }
        self.init(percentByte: packet.byte(1), chargingByte: packet.byte(2))
    }

    init?(percentByte: UInt8, chargingByte: UInt8) {
        guard percentByte <= 100, chargingByte <= 1 else { return nil }
        self.init(percent: Int(percentByte), charging: chargingByte == 1)
    }
}

/// One live reading (§8): a 0x69 packet with byte 1 the kind, byte 2 an error code (0 = OK; 1 was seen
/// on the charger or when the ring was not worn) and byte 3 the value.
public struct LiveReading: Hashable, Sendable {
    public let kind: LiveKind
    public let errorCode: UInt8
    public let value: Int

    /// Whether the ring reported no error. Only then is `value` a reading.
    public var isOK: Bool { errorCode == 0 }

    /// Nil for another id, an error reply or an unknown kind byte.
    public init?(packet: RingPacket) {
        guard packet.id == RingCommandID.liveStart, let kind = LiveKind(rawValue: packet.byte(1)) else { return nil }
        self.kind = kind
        self.errorCode = packet.byte(2)
        self.value = Int(packet.byte(3))
    }
}

/// Packets the ring sends without a request (§8).
public enum DeviceEvent: Hashable, Sendable {
    /// 0x73 kind 0x0C: byte 2 = percent, byte 3 = charging.
    case batteryUpdate(BatteryStatus)
    /// 0x73 kind 0x01.
    case newHeartRateData
    /// 0x73 kind 0x03.
    case newSpO2Data
    /// 0x73 kind 0x04.
    case newStepData
    /// 0x73 kind 0x12.
    case liveActivity
    /// 0x73 with a kind §8 does not list, or a battery update whose values are out of range.
    case otherDeviceEvent(kind: UInt8)
    /// 0x2F: packet-size indicator (byte 1, observed 244).
    case packetSize(Int)
    /// 0x02: button or gesture event (byte 1 as sent). Never observed on the R09.
    case button(UInt8)

    /// Nil for any packet that is not one of the unsolicited ids of §8.
    public init?(packet: RingPacket) {
        switch packet.id {
        case RingCommandID.deviceEvent:
            let kind = packet.byte(1)
            switch kind {
            case 0x0C:
                if let status = BatteryStatus(percentByte: packet.byte(2), chargingByte: packet.byte(3)) {
                    self = .batteryUpdate(status)
                } else {
                    self = .otherDeviceEvent(kind: kind)
                }
            case 0x01: self = .newHeartRateData
            case 0x03: self = .newSpO2Data
            case 0x04: self = .newStepData
            case 0x12: self = .liveActivity
            default: self = .otherDeviceEvent(kind: kind)
            }
        case RingCommandID.packetSize:
            self = .packetSize(Int(packet.byte(1)))
        case RingCommandID.buttonEvent:
            self = .button(packet.byte(1))
        default:
            return nil
        }
    }
}
