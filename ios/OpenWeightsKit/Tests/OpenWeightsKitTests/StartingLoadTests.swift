import Foundation
import Testing
@testable import OpenWeightsKit

/// Weighted sets with no weight and no effort to go by (an exercise added mid-workout, a plan
/// set that gives only reps) start from the user's own history.
struct StartingLoadTests {
    func workouts() throws -> Workouts {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.imperial)
        return Workouts(db: db)
    }

    /// Logs one session of an exercise, each set as (load, reps).
    func log(_ w: Workouts, _ id: String, _ sets: [(Double, Int)], rpe: Double? = nil, daysAgo: Double = 3) throws {
        var d = w.emptyDraft(gym: nil, now: Date.now.addingTimeInterval(-daysAgo * 86400))
        var item = try w.item(for: id, group: 0, gym: nil)
        item.sets = sets.map { l, r in
            var s = WorkoutDraft.PlannedSet(targetReps: .exact(r), suggestedLoad: l)
            s.rpe = rpe; s.done = true
            return s
        }
        d.items = [item]
        try w.finish(d, sessionRpe: nil, endedAt: d.startedAt.addingTimeInterval(1800))
    }

    /// One planned exercise, 3 sets with this intensity.
    func planned(_ w: Workouts, _ id: String, reps: String = "10", intensity: String = "{}", phase: String = "main",
                 progression: String = "auto") throws -> WorkoutDraft.Item {
        let s = try JSONDecoder().decode(SessionPlan.self, from: Data("""
        {"ref":"A","name":"Day","estimated_minutes":20,"blocks":[{"type":"straight","phase":"\(phase)","exercises":[
          {"exercise_id":"\(id)","name":"Move","progression":"\(progression)","sets":[{"count":3,"reps":\(reps),"intensity":\(intensity)}]}]}]}
        """.utf8))
        return try w.draft(plan: nil, session: s, gym: nil).items[0]
    }

    @Test func addedExerciseStartsFromHistory() throws {
        let w = try workouts()
        try log(w, "incline_dumbbell_press", [(40, 10), (40, 10)], rpe: 8.5)
        let item = try w.item(for: "incline_dumbbell_press", group: 0, gym: nil)
        // 8 reps with 2 left, from 40 × 10 with 1 to 2 left: 41.5, on 5 lb dumbbells.
        #expect(item.sets.map(\.load) == [40])
        #expect(item.sets.map(\.suggestedLoad) == [40])
    }

    @Test func addedExerciseWithOnlyLongSetsUsesLastWeight() throws {
        let w = try workouts()
        try log(w, "face_pull", [(50, 15)], daysAgo: 9)
        try log(w, "face_pull", [(30, 20), (40, 15)])
        #expect(try w.item(for: "face_pull", group: 0, gym: nil).sets[0].load == 40)
    }

    /// Old heavy days don't count over what was lifted last time.
    @Test func neverHeavierThanLastTime() throws {
        let w = try workouts()
        try log(w, "face_pull", [(140, 10)], daysAgo: 300)
        try log(w, "face_pull", [(40, 15)])
        #expect(try w.item(for: "face_pull", group: 0, gym: nil).sets[0].load == 40)
        #expect(try planned(w, "face_pull", reps: "[12,15]").sets[0].load == 40)
    }

    @Test func addedCarryUsesLastWeight() throws {
        let w = try workouts()
        var d = w.emptyDraft(gym: nil, now: .now.addingTimeInterval(-86400))
        var item = try w.item(for: "farmers_walk", group: 0, gym: nil)
        item.sets = [.init(targetDistanceM: 40, suggestedLoad: 55)]
        item.sets[0].done = true
        item.sets[0].reps = nil
        d.items = [item]
        try w.finish(d, sessionRpe: nil)
        #expect(try w.item(for: "farmers_walk", group: 0, gym: nil).sets[0].load == 55)
    }

    @Test func nothingLoggedStaysBlank() throws {
        let w = try workouts()
        #expect(try w.item(for: "incline_dumbbell_press", group: 0, gym: nil).sets[0].load == nil)
        #expect(try w.item(for: "push_up", group: 0, gym: nil).sets[0].load == nil)
        #expect(try planned(w, "incline_dumbbell_press").sets.map(\.load) == [nil, nil, nil])
    }

    @Test func plannedSetWithoutWeightOrEffortStartsFromHistory() throws {
        let w = try workouts()
        try log(w, "incline_dumbbell_press", [(40, 10)], rpe: 8)
        let item = try planned(w, "incline_dumbbell_press")
        #expect(item.sets.map(\.load) == [40, 40, 40])
        #expect(item.sets.allSatisfy { $0.targetRpe == nil }) // the plan's effort isn't made up
        #expect(try planned(w, "incline_dumbbell_press", progression: "double").sets.map(\.load) == [40, 40, 40])
    }

    @Test func whatThePlanSaysStillWins() throws {
        let w = try workouts()
        try log(w, "incline_dumbbell_press", [(40, 10)], rpe: 8)
        #expect(try planned(w, "incline_dumbbell_press", intensity: #"{"load":25}"#).sets[0].load == 25)
        // No weight on purpose, and warm-ups: a working weight there would be wrong.
        #expect(try planned(w, "incline_dumbbell_press", intensity: #"{"bodyweight":true}"#).sets[0].load == nil)
        #expect(try planned(w, "incline_dumbbell_press", phase: "warmup").sets[0].load == nil)
    }
}
