import Foundation
import GRDB

/// Changing a saved workout (#44, owner: "we should be able to modify all parts of a
/// historical workout"): it reopens in the list used while logging, every set and cardio row
/// done, and saving puts the earlier version in Recently deleted as "edited", the way the
/// assistant's edits do, so it can be put back for 30 days.
extension WorkoutDraft {
    public struct Editing: Codable, Sendable, Equatable {
        /// The session as saved: its id, and what the list doesn't show (Health links,
        /// measured calories, plan, notes) carry over unchanged.
        public var session: WorkoutSession
        /// How long it took, in minutes (without paused time).
        public var minutes: Int
        /// The workout's effort, 1–10.
        public var sessionRpe: Double?
    }
}

extension Workouts {
    /// A saved workout as a draft to change: every set and cardio row done, nothing planned.
    public func editDraft(_ sessionId: String) throws -> WorkoutDraft? {
        guard let stored = try db.writer.read({ try StoredWorkout.load(sessionId, $0) }) else { return nil }
        let units = try units()
        let gym = try gym(stored.session.gymId)
        var items: [WorkoutDraft.Item] = []
        for e in stored.exercises.sorted(by: { $0.position < $1.position }) {
            var it = try item(for: e.exerciseId, group: items.count, gym: gym)
            it.substitutedFor = e.substitutedFor
            let logs = stored.sets.filter { $0.sessionExerciseId == e.id }.sorted { $0.position < $1.position }
            if !logs.isEmpty, logs.allSatisfy(\.isWarmup) { it.phase = "warmup" }
            it.sets = logs.map { l in
                var s = WorkoutDraft.PlannedSet()
                s.load = l.loadKg.map { (units.load(fromKg: $0) * 100).rounded() / 100 }
                s.reps = l.reps
                s.timeS = l.timeS
                s.distanceM = l.distanceM
                s.rpe = l.rpe
                s.done = true
                // A rep exercise logged as a hold: seconds and no reps.
                if it.canHold == true, !it.measure.isTimed, l.reps == nil, l.timeS != nil { s.hold = true }
                return s
            }
            items.append(it)
        }
        let cardio = stored.cardio.sorted { $0.position < $1.position }.map { c -> WorkoutDraft.CardioItem in
            var x = WorkoutDraft.CardioItem(modality: c.modality, indoor: c.indoor, plan: c.intervals, minutes: Double(c.durationS) / 60)
            if let m = c.distanceM, let u = CardioUnits.unit(c.modality, units) { x.distance = (m / u.meters * 100).rounded() / 100 }
            x.avgHr = c.avgHr
            x.incline = c.inclinePct
            x.resistance = c.resistance
            x.climbs = c.climbs
            x.rpe = c.rpe
            x.done = true
            return x
        }
        let s = stored.session
        var draft = WorkoutDraft(planId: s.planId, name: s.name ?? (s.source == "healthkit" ? "Imported workout" : "Workout"),
                                 gymId: s.gymId, startedAt: s.startedAt, intent: nil, items: items, cardio: cardio)
        draft.editing = .init(session: s, minutes: max(1, Int(((s.activeSeconds ?? 0) / 60).rounded())), sessionRpe: s.sessionRpe)
        return draft
    }

    /// Saves a changed workout in place of the one it was opened from (same id); the earlier
    /// version goes to Recently deleted as "edited".
    public func saveEdit(_ draft: WorkoutDraft, now: Date = .now) throws {
        guard let e = draft.editing else { return }
        let units = try units()
        let cal = LocalCalendar(timeZone: timeZone)
        try db.writer.write { db in
            let before = try StoredWorkout.load(e.session.id, db)
            _ = try WorkoutTrash.delete(e.session.id, by: "user", reason: "edited", db, now: now)
            var s = e.session
            s.startedAt = draft.startedAt
            s.localDate = cal.day(draft.startedAt)
            s.endedAt = draft.startedAt.addingTimeInterval(Double(e.minutes * 60 + (s.pausedS ?? 0)))
            s.name = draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? e.session.name : draft.name
            s.gymId = draft.gymId
            s.sessionRpe = e.sessionRpe
            try s.insert(db)
            try Self.insertLogs(draft, sessionId: s.id, completedAt: s.endedAt ?? now, units: units, keep: before?.cardio ?? [], db)
        }
    }
}
