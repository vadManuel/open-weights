import Foundation
import Testing
@testable import OpenWeightsKit

private func seed(_ db: AppDatabase, day: String, _ exercise: String, _ sets: [HistoryImport.Set]) throws {
    let s = [HistoryImport.Session(external_id: "t:\(day):\(exercise)", started_at: "\(day)T12:00:00Z",
                                   exercises: [.init(exercise_id: exercise, sets: sets)])]
    _ = try db.writer.write { try HistoryImport(source: "test", sessions: s).apply($0, timeZone: TimeZone(identifier: "UTC")!, now: .now) }
}

/// Carries and loaded holds take last time's weight; a swapped set starts over as the new
/// exercise's own, whatever clock the old one had running.
struct SwapAtomicTests {
    static let gym = Gym(name: "Home", items: ["dumbbells", "kettlebells", "pull_up_bar", "cable_machine", "lat_pulldown"])

    static func session(_ json: String) throws -> SessionPlan {
        try JSONDecoder().decode(SessionPlan.self, from: Data(json.utf8))
    }

    @Test func aCarryPlannedByEffortGetsLastTimesWeight() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.imperial)
        let lb = 0.45359237
        try seed(db, day: "2026-07-04", "farmers_walk", [.init(load_kg: 55 * lb, distance_m: 30), .init(load_kg: 55 * lb, distance_m: 30)])
        let plan = try Self.session("""
        {"ref":"B","name":"Grip","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"farmers_walk","name":"Farmer's Walk","sets":[{"count":3,"distance_m":30,"intensity":{"rpe":8}}]}]}]}
        """)
        let w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        #expect(w.items[0].sets.map(\.suggestedLoad) == [55, 55, 55])
        #expect(w.items[0].sets.map(\.load) == [55, 55, 55])
        // A fixed weight in the plan still wins.
        let fixed = try Self.session("""
        {"ref":"B","name":"Grip","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"farmers_walk","name":"Farmer's Walk","sets":[{"count":1,"distance_m":30,"intensity":{"load":40}}]}]}]}
        """)
        #expect(try Workouts(db: db).draft(plan: nil, session: fixed, gym: Self.gym).items[0].sets[0].suggestedLoad == 40)
    }

    @Test func swappingToACarryUsesLastTimesWeightAndRepsToTimedResetsTargets() throws {
        let db = try AppDatabase.inMemory()
        try db.setSetting(.units, Units.metric)
        try seed(db, day: "2026-07-04", "farmers_walk", [.init(load_kg: 24, distance_m: 30)])
        let plan = try Self.session("""
        {"ref":"B","name":"Back","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"lat_pulldown","name":"Lat Pulldown","sets":[{"count":2,"reps":10,"intensity":{"rpe":8}}]}]}]}
        """)
        var w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        try Workouts(db: db).swap(&w, item: 0, to: "farmers_walk", gym: Self.gym)
        #expect(w.items[0].sets.allSatisfy { $0.load == 24 })
        var v = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        try Workouts(db: db).swap(&v, item: 0, to: "dumbbell_grip_hold", gym: Self.gym)
        #expect(v.items[0].measure == .loadTime)
        #expect(v.items[0].sets.allSatisfy { $0.targetReps == nil && $0.reps == nil && $0.targetTimeS == 30 })
    }

    /// Dead hang swapped for lat pulldown while its get-ready or hold runs: the clock never
    /// logs the pulldown; it waits for Set done like any rep set.
    @Test func aSwapMidHoldStartsTheSetOverAsTheNewExercise() throws {
        let db = try AppDatabase.inMemory()
        let plan = try Self.session("""
        {"ref":"B","name":"Back","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"dead_hang","name":"Dead Hang","sets":[{"count":2,"time_s":30,"intensity":{"bodyweight":true}}]}]}]}
        """)
        for running in [GuideState.Phase.ready, .hold] {
            var w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
            let t = Date(timeIntervalSince1970: 0)
            _ = w.startGuide(now: t)
            #expect(w.guide?.phase == .ready)
            if running == .hold { _ = w.skipClock(now: t) }
            #expect(w.guide?.phase == running)
            let ids = Set(w.items[0].sets.map(\.id))
            try Workouts(db: db).swap(&w, item: 0, to: "lat_pulldown", gym: Self.gym)
            _ = w.restartStep(ids: ids, now: t.addingTimeInterval(5))
            #expect(w.guide?.phase == .set && w.guide?.endsAt == nil)
            _ = w.tick(now: t.addingTimeInterval(120)) // the old clock's end has long passed
            #expect(w.items[0].sets.allSatisfy { !$0.done })
            #expect(w.guide?.phase == .set)
        }
    }

    @Test func aSwapToAnotherHoldGetsItsOwnGetReady() throws {
        let db = try AppDatabase.inMemory()
        let plan = try Self.session("""
        {"ref":"B","name":"Grip","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"dead_hang","name":"Dead Hang","sets":[{"count":1,"time_s":30,"intensity":{"bodyweight":true}}]}]}]}
        """)
        var w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        let t = Date(timeIntervalSince1970: 0)
        _ = w.startGuide(now: t)
        _ = w.skipClock(now: t) // hanging
        let ids = Set(w.items[0].sets.map(\.id))
        try Workouts(db: db).swap(&w, item: 0, to: "dumbbell_grip_hold", gym: Self.gym)
        let later = t.addingTimeInterval(20)
        #expect(w.restartStep(ids: ids, now: later) == [.getReady])
        #expect(w.guide?.phase == .ready && w.guide?.endsAt == later.addingTimeInterval(WorkoutDraft.getReadySeconds))
        #expect(w.guide?.heldFrom == nil)
    }

    @Test func aSwapOfAnotherExerciseLeavesTheRunningHoldAlone() throws {
        let db = try AppDatabase.inMemory()
        let plan = try Self.session("""
        {"ref":"B","name":"Grip","estimated_minutes":20,"blocks":[
          {"type":"straight","exercises":[{"exercise_id":"dead_hang","name":"Dead Hang","sets":[{"count":1,"time_s":30,"intensity":{"bodyweight":true}}]}]},
          {"type":"straight","exercises":[{"exercise_id":"lat_pulldown","name":"Lat Pulldown","sets":[{"count":2,"reps":10,"intensity":{"rpe":8}}]}]}]}
        """)
        var w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        let t = Date(timeIntervalSince1970: 0)
        _ = w.startGuide(now: t)
        _ = w.skipClock(now: t)
        let before = w.guide
        let ids = Set(w.items[1].sets.map(\.id))
        try Workouts(db: db).swap(&w, item: 1, to: "one_arm_dumbbell_row", gym: Self.gym)
        #expect(w.restartStep(ids: ids, now: t.addingTimeInterval(5)).isEmpty)
        #expect(w.guide == before)
    }

    @Test func aClockNeverLogsASetThatStoppedBeingTimed() throws {
        let db = try AppDatabase.inMemory()
        let plan = try Self.session("""
        {"ref":"B","name":"Grip","estimated_minutes":20,"blocks":[{"type":"straight","exercises":[
          {"exercise_id":"dead_hang","name":"Dead Hang","sets":[{"count":1,"time_s":30,"intensity":{"bodyweight":true}}]}]}]}
        """)
        var w = try Workouts(db: db).draft(plan: nil, session: plan, gym: Self.gym)
        let t = Date(timeIntervalSince1970: 0)
        _ = w.startGuide(now: t)
        _ = w.skipClock(now: t)
        // Changed under the clock without the guide being told.
        try Workouts(db: db).swap(&w, item: 0, to: "lat_pulldown", gym: Self.gym)
        _ = w.tick(now: t.addingTimeInterval(60))
        #expect(!w.items[0].sets[0].done && w.guide?.phase == .set)
    }
}
