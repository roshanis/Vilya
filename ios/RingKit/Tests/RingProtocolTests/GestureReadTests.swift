// RingProtocolTests: the gesture setting read (0x3B), the one request not from docs/PROTOCOL.md. Its
// bytes come from the gesture design, stage A: `3B 01 01`, bytes 3 to 14 zero, the usual checksum.
// Reply packets here are hand-made with synthetic values; the reply layout after the id is a guess.
import Foundation
import XCTest
@testable import RingProtocol
import RingTime

final class GestureReadTests: XCTestCase {
    func testTheReadIs3B0101ThenZerosAndTheChecksum() throws {
        let encoded = try RingCommand.gestureRead.encoded()
        XCTAssertEqual(encoded.characteristic, .uartWrite)
        XCTAssertEqual(encoded.hex, "3B 01 01 00 00 00 00 00 00 00 00 00 00 00 00 3D")
        XCTAssertEqual(encoded.bytes, packetBytes("3B 01 01"))
        XCTAssertEqual(RingCommand.gestureRead.uartID, 0x3B)
        XCTAssertEqual(RingCommandID.gestureSetting, 0x3B)
        XCTAssertEqual(RingCommand.gestureRead.characteristic, .uartWrite)
        XCTAssertFalse(RingCommandID.neverSent.contains(0x3B))
        XCTAssertNoThrow(try RingPacket(validating: encoded.bytes))
    }

    func testAReplyStartingWith3BEndsTheRead() {
        XCTAssertEqual(RingCommand.gestureRead.completionRule, .singleReply(id: 0x3B, replyOptional: false))
        var t = ReplyTracker(command: .gestureRead)
        XCTAssertEqual(t.accept(packet("73 12 01")), .unrelated)
        XCTAssertEqual(t.accept(packet("3C 01 01 00 05")), .unrelated)
        XCTAssertEqual(t.accept(packet("03 40 00")), .unrelated)
        XCTAssertEqual(t.accept(packet("3B 01 01 00 06")), .complete)
        XCTAssertEqual(t.state, .complete)
        XCTAssertEqual(t.accept(packet("3B 01 01 00 06")), .unrelated)
    }

    func testTheErrorFormBBFailsTheRead() {
        var t = ReplyTracker(command: .gestureRead)
        XCTAssertEqual(t.accept(packet("83")), .unrelated)
        XCTAssertEqual(t.accept(packet("BB")), .failed(.errorReply(id: 0xBB)))
        XCTAssertEqual(t.state, .failed(.errorReply(id: 0xBB)))
    }
}
