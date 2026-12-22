import Foundation
import Testing
@testable import OpenWeightsKit

/// The kind of day Plan's board, Today's week and the widgets show, each week's usual effort,
/// and workouts done on another day counting for the day they were planned.
struct SessionKindTests {
    let cal = LocalCalendar(timeZone: TimeZone(identifier: "UTC")!)

    /// Lifts Mon/Wed/Fri (an elliptical warm-up each), runs Tue/Thu (knee prep first, calf work
    /// after), a bike on Saturday; effort 7, then 8, then an easy week.
    static let program = try! JSONDecoder().decode(ProgramPlan.self, from: Data("""
    {"based_on_snapshot_id":"S","name":"Block","intent":"x","start_date":"2026-12-07","split":"A/B/C + runs","calendar_weeks":true,
     "days":["mon","tue","wed","thu","fri","sat"],
     "templates":[
      {"ref":"A","name":"Strength A","estimated_minutes":60,"blocks":[
        {"type":"cardio","phase":"warmup","modality":"elliptical","segments":[{"kind":"steady","duration_s":360}]},
        {"type":"straight","exercises":[{"exercise_id":"incline_dumbbell_press","name":"Incline press","sets":[{"count":3,"reps":10,"intensity":{"rpe":7}}]},
                                        {"exercise_id":"dumbbell_lunge","name":"Lunge","sets":[{"count":3,"reps":8,"intensity":{"rpe":7}}]}]}]},
      {"ref":"R","name":"Run: easy","estimated_minutes":35,"blocks":[
        {"type":"straight","phase":"warmup","exercises":[{"exercise_id":"dumbbell_split_squat","name":"Split squat","sets":[{"count":1,"reps":8,"intensity":{"load":5}}]}]},
        {"type":"cardio","modality":"run","segments":[{"kind":"steady","duration_s":1200}]},
        {"type":"straight","phase":"cooldown","exercises":[{"exercise_id":"dumbbell_calf_raise","name":"Calf raise","sets":[{"count":2,"reps":12,"intensity":{"bodyweight":true}}]}]}]},
      {"ref":"B","name":"Strength B","estimated_minutes":60,"blocks":[
        {"type":"straight","exercises":[{"exercise_id":"lat_pulldown","name":"Pulldown","sets":[{"count":3,"reps":8,"intensity":{"rpe":7}}]}]}]},
      {"ref":"C","name":"Strength C","estimated_minutes":55,"blocks":[
        {"type":"straight","exercises":[{"exercise_id":"dumbbell_shoulder_press","name":"Press","sets":[{"count":3,"reps":10,"intensity":{"rpe":7}}]}]}]},
      {"ref":"K","name":"Bike: easy","estimated_minutes":40,"blocks":[
        {"type":"cardio","modality":"bike","indoor":true,"segments":[{"kind":"steady","duration_s":2400}]}]}],
     "rotation":["A","R","B","R","C","K"],
     "weeks":[{"week":1,"phase":"accumulation"},{"week":2,"phase":"accumulation","rpe_offset":1},{"week":3,"phase":"deload","rpe_offset":-1}]}
    """.utf8))

    @Test func kindsFollowTheMainPart() {
        let s = ProgramSchedule(Self.program, calendar: cal)
        // The warm-up elliptical and the run's knee prep and calf work don't count.
        #expect(s.entries.prefix(6).map(\.session.kind) == [.lift, .run, .lift, .run, .lift, .bike])
        #expect(SessionKind.of(modality: "elliptical") == .cardio)
        #expect(SessionKind.of(modality: "hike") == .walk)
        #expect(SessionKind.of(modality: "ski_erg") == .row)
        #expect(SessionKind.primary([.run, .lift]) == .lift)
        #expect(SessionKind.primary([.run, .bike]) == .run)
        #expect(Stretching.routines[0].kind == .stretch)
    }

    @Test func longCardioAfterAFewLiftsIsCardio() {
        let s = SessionPlan(ref: "x", name: "Row and core", estimated_minutes: 45, blocks: [
            Block(type: "cardio", modality: "row", segments: [Segment(kind: "steady", duration_s: 1800)]),
            Block(type: "straight", exercises: [Prescription(exercise_id: "crunch", name: "Crunch", sets: [SetGroup(count: 3, reps: .exact(15), intensity: Intensity(bodyweight: true))])]),
        ])
        #expect(s.kind == .row) // 30 min of rowing beats 3 sets
    }

    @Test func eachWeeksEffort() {
        let s = ProgramSchedule(Self.program, calendar: cal)
        #expect(s.effort(week: 1) == 7)
        #expect(s.effort(week: 2) == 8)
        #expect(s.effort(week: 3) == 6)
    }

    @Test func lateWorkoutsCountForTheirPlannedDay() {
        let s = ProgramSchedule(Self.program, calendar: cal)
        // Week 2: Strength A (Mon 14th) logged from the program on Tuesday; Strength B (Wed 16th)
        // logged Thursday under an older copy of the program, matched by name.
        let a = s.entries.first { $0.date == "2026-12-14" }!
        let b = s.entries.first { $0.date == "2026-12-16" }!
        let done = s.done(linked: [a.id], logged: [
            (id: "1", day: "2026-12-15", name: "Strength A", planId: "p:\(a.id)"),
            (id: "2", day: "2026-12-17", name: "Strength B", planId: "old:w2-3"),
            (id: "3", day: "2026-12-17", name: "Free lift", planId: nil),
        ], programId: "p", calendar: cal)
        #expect(done == [a.id, b.id])
        let map = s.attribution(logged: [
            (id: "1", day: "2026-12-15", name: "Strength A", planId: "p:\(a.id)"),
            (id: "2", day: "2026-12-17", name: "Strength B", planId: "old:w2-3"),
            (id: "3", day: "2026-12-17", name: "Free lift", planId: nil),
        ], programId: "p", calendar: cal)
        #expect(map == ["1": a.id, "2": b.id])
        // A same-named workout in another week doesn't count.
        let other = s.done(linked: [], logged: [(id: "4", day: "2026-12-22", name: "strength b ", planId: nil)], programId: "p", calendar: cal)
        #expect(other == [s.entries.first { $0.date == "2026-12-23" }!.id])
    }
}
