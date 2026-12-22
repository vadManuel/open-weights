import Foundation
import GRDB
import Testing
@testable import OpenWeightsKit

/// Changing a saved workout (#44): it reopens with every set and cardio row as logged, saves
/// in place, and the earlier version can be put back.
struct EditWorkoutTests {
    @Test func aRunLoggedAt2MilesBecomes1Point2() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.imperial)
        let workouts = Workouts(db: db)
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        var w = workouts.emptyDraft(gym: nil, now: start)
        w.name = "Run and press"
        var press = try workouts.item(for: "dumbbell_shoulder_press", group: 0, gym: nil)
        press.sets = (0..<2).map { _ in var s = press.sets[0]; s.id = UUID(); s.load = 30; s.reps = 10; s.rpe = 8; s.done = true; return s }
        w.items = [press]
        var run = WorkoutDraft.CardioItem(modality: "run", indoor: true, minutes: 20)
        run.distance = 2.0
        run.incline = 2
        run.done = true
        w.cardio = [run]
        let id = try workouts.finish(w, sessionRpe: 6, endedAt: start.addingTimeInterval(1800))
        try db.writer.write { try $0.execute(sql: "UPDATE cardio_log SET max_hr = 171 WHERE session_id = ?", arguments: [id]) }

        // Reopened: everything as logged, all done.
        var edit = try #require(try workouts.editDraft(id))
        #expect(edit.editing?.session.id == id && edit.editing?.minutes == 30 && edit.editing?.sessionRpe == 6)
        #expect(edit.items.count == 1 && edit.items[0].sets.map(\.load) == [30, 30] && edit.items[0].sets.allSatisfy(\.done))
        #expect(edit.cardio.first?.distance == 2.0 && edit.cardio.first?.incline == 2 && edit.cardio.first?.minutes == 20)

        // Fix the miles and the second set's reps, an effort of 7, the day before.
        edit.cardio[0].distance = 1.2
        edit.items[0].sets[1].reps = 8
        edit.editing?.sessionRpe = 7
        edit.startedAt = start.addingTimeInterval(-86_400)
        try workouts.saveEdit(edit)

        let after = try #require(try db.writer.read { try StoredWorkout.load(id, $0) })
        #expect(after.session.sessionRpe == 7 && after.session.startedAt == start.addingTimeInterval(-86_400))
        #expect(after.session.endedAt == start.addingTimeInterval(-86_400 + 1800)) // same 30 min
        #expect(abs((after.cardio.first?.distanceM ?? 0) - 1.2 * 1609.344) < 1)
        #expect(after.cardio.first?.maxHr == 171) // kept: the list doesn't show it
        #expect(after.sets.sorted { $0.position < $1.position }.map(\.reps) == [10, 8])

        // The earlier version is in Recently deleted, and putting it back swaps them.
        let trash = try db.writer.read { try WorkoutTrash.list($0) }
        #expect(trash.first?.sessionId == id && trash.first?.reason == "edited")
        try db.writer.write { _ = try WorkoutTrash.restore(id, by: "user", $0, now: .now) }
        let back = try #require(try db.writer.read { try StoredWorkout.load(id, $0) })
        #expect(abs((back.cardio.first?.distanceM ?? 0) - 2.0 * 1609.344) < 1 && back.session.sessionRpe == 6)
    }

    @Test func aRemovedSetIsGoneAndAHoldStaysAHold() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.metric)
        let workouts = Workouts(db: db)
        var w = workouts.emptyDraft(gym: nil, now: .now)
        var plank = try workouts.item(for: "plank", group: 0, gym: nil)
        plank.sets = (0..<3).map { _ in var s = plank.sets[0]; s.id = UUID(); s.timeS = 45; s.done = true; return s }
        w.items = [plank]
        let id = try workouts.finish(w, sessionRpe: 5)
        var edit = try #require(try workouts.editDraft(id))
        #expect(edit.items[0].sets.map(\.timeS) == [45, 45, 45])
        edit.items[0].sets[2].done = false // unticked: not saved
        try workouts.saveEdit(edit)
        let after = try #require(try db.writer.read { try StoredWorkout.load(id, $0) })
        #expect(after.sets.count == 2 && after.sets.allSatisfy { $0.timeS == 45 })
    }
}
