import Foundation
import NexusCore
import Testing

@testable import NexusCanvas

private func d(_ s: String) -> TaskDate { TaskDate(s)! }

/// A starter's scheduled tasks keep to working days, as the Gantt view counts them (OPN-61,
/// the M50 gap in D470): counted from the day the starter is used in calendar days, then a
/// start or milestone on a weekend moves to Monday and a finish on one back to Friday.
@MainActor
struct StarterScheduleTests {
    /// A dated starter with the given tasks: (topic, start, days).
    static func starter(_ tasks: [(String, Int?, Int)]) throws -> Starter {
        let details = tasks.map { t in
            var o: [String: Any] = ["topic": t.0, "days": t.2]
            if let s = t.1 { o["start"] = s }
            return o
        }
        let file: [String: Any] = [
            "id": "plan", "name": "Plan", "summary": "A plan", "kicker": "GANTT", "category": "planning",
            "type": "treeTable", "title": "Plan", "order": 1, "outline": ["Plan"] + tasks.map { "  \($0.0)" },
            "details": details,
        ]
        return try Starter(json: JSONSerialization.data(withJSONObject: file))
    }

    static func task(_ c: Canvas, _ text: String) throws -> (id: NodeID, todo: Todo) {
        let n = try #require(c.nodes.first { $0.value.text == text }, "\(text)")
        return (n.key, try #require(n.value.todo, "\(text) is a task"))
    }

    @Test func aWeekendStartOrFinishMovesToAWorkingDay() throws {
        // Monday 5 January 2026: day 5 is a Saturday, day 6 a Sunday.
        let s = try Self.starter([("Saturday start", 5, 5), ("Sunday finish", 2, 5), ("Sunday milestone", nil, 6)])
        let c = s.canvas(id: "c1", today: d("2026-01-05"))
        let (satID, sat) = try Self.task(c, "Saturday start")
        #expect(sat.start == d("2026-01-12") && sat.due == d("2026-01-14"), "Sat 10 to Wed 14 runs Mon 12 to Wed 14")
        let sun = try Self.task(c, "Sunday finish").todo
        #expect(sun.start == d("2026-01-07") && sun.due == d("2026-01-09"), "Wed 7 to Sun 11 runs Wed 7 to Fri 9")
        let milestone = try Self.task(c, "Sunday milestone").todo
        #expect(milestone.start == nil && milestone.due == d("2026-01-12"), "a Sunday milestone is on Monday")
        #expect(c.span(of: satID)?.workingDays == 3)
    }

    @Test func usedOnAWeekendTheFirstTaskStartsOnMonday() throws {
        let s = try Self.starter([("First", 0, 3), ("Milestone", nil, 1)])
        let c = s.canvas(id: "c1", today: d("2026-01-10"))  // a Saturday
        let first = try Self.task(c, "First").todo
        #expect(first.start == d("2026-01-12"), "Saturday's task starts on Monday")
        #expect(first.due == d("2026-01-12"), "Sat 10 to Mon 12 leaves Monday")
        #expect(try Self.task(c, "Milestone").todo.due == d("2026-01-12"))
    }

    /// A chain of tasks, each starting the day after the last one's last day, across two
    /// weekends: with finish-to-start dependencies added, none is broken and each task starts
    /// the working day after the one before ends.
    @Test func aChainAcrossAWeekendStaysTightAndUnbroken() throws {
        let chain: [(String, Int?, Int)] = [("A", 0, 4), ("B", 4, 5), ("C", 9, 3), ("D", 12, 4)]
        var c = try Self.starter(chain).canvas(id: "c1", today: d("2026-01-05"))
        let ids = try chain.map { try Self.task(c, $0.0).id }
        let before = TaskSchedule(c).spans
        var undo = UndoStack()
        c.edit("Chain", undo: &undo) { e in
            for (a, b) in zip(ids, ids.dropFirst()) { try! e.addDependency(b, on: a) }
        }
        let cal = c.workCalendar
        let plan = TaskSchedule(c)
        #expect(plan.edges.count == 3)
        #expect(plan.violations.isEmpty, "no dependency is broken")
        // Adding a dependency moves a successor that starts too early; none had to move.
        for id in ids { #expect(plan.spans[id] == before[id], "\(c.nodes[id]?.text ?? "") kept its dates") }
        #expect(plan.spans[ids[1]]?.start == d("2026-01-09") && plan.spans[ids[1]]?.finish == d("2026-01-13"))
        #expect(plan.spans[ids[3]]?.start == d("2026-01-19"), "D's Saturday start moves to Monday")
        for (a, b) in zip(ids, ids.dropFirst()) {
            let pa = try #require(plan.spans[a])
            let pb = try #require(plan.spans[b])
            #expect(pb.start == cal.shift(pa.finish, by: 1), "the next working day after the last")
        }
        for id in ids {
            let span = try #require(plan.spans[id])
            #expect(cal.isWorking(span.start) && cal.isWorking(span.finish))
        }
    }

    /// Every built-in starter, used on each day of a week: no task starts, finishes or falls
    /// due on a weekend, and a phase written to follow another (its start is the other's start
    /// plus its days) starts the working day after the other ends.
    @Test func builtInStartersKeepToWorkingDays() throws {
        let dated = StarterLibrary.templates.filter { $0.details.contains { $0.start != nil || $0.days != nil } }
        #expect(dated.count >= 4)
        for offset in 0..<7 {
            let today = TaskDate(day: d("2026-01-05").day + offset)
            for s in dated {
                let c = s.canvas(id: "c1", today: today)
                let cal = c.workCalendar
                for n in c.nodes.values {
                    guard let t = n.todo else { continue }
                    if let start = t.start { #expect(cal.isWorking(start), "\(s.id), \(today): \(n.text) starts") }
                    if let due = t.due { #expect(cal.isWorking(due), "\(s.id), \(today): \(n.text) ends") }
                }
                for a in s.details {
                    guard let sa = a.start, let days = a.days else { continue }
                    // A task that falls wholly on a weekend keeps one day, its Monday.
                    let first = TaskDate(day: today.day + sa)
                    guard cal.workingDays(from: first, through: first.adding(days: days - 1)) > 0 else { continue }
                    for b in s.details where b.start == sa + days {
                        let ta = try Self.task(c, a.topic).todo
                        let tb = try Self.task(c, b.topic).todo
                        #expect(
                            tb.start == ta.due.map { cal.shift($0, by: 1) },
                            "\(s.id), \(today): \(b.topic) follows \(a.topic)")
                    }
                }
            }
        }
    }
}
