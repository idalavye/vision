import Foundation
import Observation

// "now" must not stay "now": a relative label is read against the app's clock, and moving the clock redraws it.

extension Snapshotter {
    private final class Flag: @unchecked Sendable { var raised = false }

    static func clock() {
        func check(_ ok: Bool, _ what: String) { print("clock: \(ok ? "ok" : "FAIL") \(what)") }
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date.now
        let at = stamp.string(from: start.addingTimeInterval(-50))
        Clock.shared.move(to: start)
        defer { Clock.shared.move() }

        let redrawn = Flag()
        var first = ""
        // What SwiftUI does around a view's body: it draws again when something read here changes.
        withObservationTracking { first = Rel.ago(at) } onChange: { redrawn.raised = true }
        Clock.shared.move(to: start.addingTimeInterval(20))
        check(first == "now" && redrawn.raised, "a label that says now is drawn again when the clock moves")
        check(Rel.ago(at) == "1m", "and then says how long ago it was")
        check(Rel.ago(at, now: start.addingTimeInterval(3 * 3600)) == "3h" && Rel.ago("not a date") == "", "hours are counted, and a time that cannot be read says nothing")
    }
}
