import Foundation
import Testing

struct TimeZoneTests {
    /// The test plans set `TZ=Pacific/Auckland` so date code is never tested only in the Mac's or
    /// the runner's zone. If this fails, a plan lost its environment entry.
    @Test func runsInAucklandTimeZone() {
        #expect(TimeZone.current.identifier == "Pacific/Auckland")
    }
}
