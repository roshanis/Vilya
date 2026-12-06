// RingProtocolTests: synthetic dates for tests.
import RingTime

enum RingDayFixture {
    static func day(_ text: String) -> RingDay { RingDay(iso: text)! }
    static func second(_ text: String) -> WallSecond { WallSecond(iso: text)! }
}
