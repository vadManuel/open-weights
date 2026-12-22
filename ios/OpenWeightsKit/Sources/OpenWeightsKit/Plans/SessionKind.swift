import Foundation

/// What kind of session a day holds, at a glance: its symbol on Plan's board, Today's week
/// and the widgets. Done days show the tick instead. Few kinds on purpose: elliptical and
/// stair stepper look alike at a glance, so they're other cardio, with climbing.
public enum SessionKind: String, Codable, Sendable, CaseIterable {
    case lift, run, walk, bike, row, swim, cardio, stretch

    /// The SF Symbol.
    public var symbol: String {
        switch self {
        case .lift: "dumbbell.fill"
        case .run: "figure.run"
        case .walk: "figure.walk"
        case .bike: "figure.outdoor.cycle"
        case .row: "figure.rower"
        case .swim: "figure.pool.swim"
        case .cardio: "figure.mixed.cardio"
        case .stretch: "figure.flexibility"
        }
    }

    /// For VoiceOver: "Tuesday, run, planned".
    public var word: String {
        switch self {
        case .lift: "lift"
        case .run: "run"
        case .walk: "walk"
        case .bike: "ride"
        case .row: "row"
        case .swim: "swim"
        case .cardio: "cardio"
        case .stretch: "stretch"
        }
    }

    /// A cardio block's machine or sport.
    public static func of(modality: String) -> SessionKind {
        switch modality {
        case "run": .run
        case "walk", "hike": .walk
        case "bike": .bike
        case "row", "ski_erg": .row
        case "swim": .swim
        default: .cardio
        }
    }

    /// Of several sessions on one day, the one to show: lifts win, else the first.
    public static func primary(_ kinds: [SessionKind]) -> SessionKind? {
        kinds.contains(.lift) ? .lift : kinds.first
    }

    /// A lifted set counts as about this long next to cardio's minutes.
    static let secondsPerSet = 150
}

extension SessionPlan {
    /// The session's kind: a stretch session; else whichever takes longer in the main part,
    /// its lifts or its cardio (warm-ups and cool-downs don't count, so a run's knee prep and
    /// a lift day's elliptical warm-up leave it a run and a lift).
    public var kind: SessionKind {
        if isStretch { return .stretch }
        let main = blocks.filter { $0.phase == nil || $0.phase == "main" }
        let counted = main.isEmpty ? blocks : main
        var cardio: [String: Int] = [:]
        var lifted = 0
        for b in counted {
            if b.type == "cardio" {
                cardio[b.modality ?? "other", default: 0] += max(60, Self.seconds(b.segments ?? []))
            } else {
                for p in b.exercises ?? [] where !Stretching.isStretch(p.exercise_id) {
                    lifted += p.sets.reduce(0) { $0 + $1.count } * SessionKind.secondsPerSet
                }
            }
        }
        let top = cardio.max { $0.value < $1.value }
        if let top, top.value > lifted { return SessionKind.of(modality: top.key) }
        if lifted > 0 { return .lift }
        return top.map { SessionKind.of(modality: $0.key) } ?? .cardio
    }

    static func seconds(_ segments: [Segment]) -> Int {
        segments.reduce(0) { $0 + ($1.duration_s ?? 0) + Self.seconds($1.segments ?? []) * max(1, $1.times ?? 1) }
    }
}

extension ProgramSchedule {
    /// The usual effort (RPE) a week asks for: the middle of its lifts' targets, to the
    /// half point. Nil when the week has no RPE targets.
    public func effort(week: Int) -> Double? {
        let rpes = entries.filter { $0.week == week }.flatMap { e in
            e.session.blocks.filter { $0.phase == nil || $0.phase == "main" }.flatMap { b in
                (b.exercises ?? []).flatMap { p in p.sets.flatMap { g in Array(repeating: g.intensity.rpe, count: g.count).compactMap { $0 } } }
            }
        }.sorted()
        guard !rpes.isEmpty else { return nil }
        let mid = rpes.count % 2 == 1 ? rpes[rpes.count / 2] : (rpes[rpes.count / 2 - 1] + rpes[rpes.count / 2]) / 2
        return (mid * 2).rounded() / 2
    }

    /// Program sessions done, by entry id: the ones logged from them, plus logged workouts
    /// with the same name in the same calendar week that aren't linked to a session of this
    /// program (a workout logged before the program was sent again, or started empty and
    /// named the same). A late workout counts for the day it was planned.
    public func done(linked: Set<String>, logged: [(id: String, day: String, name: String?, planId: String?)],
                     programId: String, calendar: LocalCalendar) -> Set<String> {
        linked.union(attribution(logged: logged, programId: programId, calendar: calendar).values)
    }

    /// Which program session each logged workout stands for (logged id → entry id): the one
    /// it was started from, else the same name in its calendar week, the nearest planned
    /// before it (done late), else the nearest after (done early).
    public func attribution(logged: [(id: String, day: String, name: String?, planId: String?)],
                            programId: String, calendar: LocalCalendar) -> [String: String] {
        let prefix = programId + ":"
        let ids = Set(entries.map(\.id))
        var out: [String: String] = [:]
        for l in logged {
            if let p = l.planId, p.hasPrefix(prefix), ids.contains(String(p.dropFirst(prefix.count))) { out[l.id] = String(p.dropFirst(prefix.count)) }
        }
        for l in logged.sorted(by: { $0.day < $1.day }) where out[l.id] == nil && !(l.planId?.hasPrefix(prefix) ?? false) {
            guard let name = l.name.map(Self.key), !name.isEmpty else { continue }
            let taken = Set(out.values)
            let monday = calendar.weekStart(l.day)
            let open = entries.filter { !taken.contains($0.id) && calendar.weekStart($0.date) == monday && Self.key($0.session.name) == name }
            if let e = open.last(where: { $0.date <= l.day }) ?? open.first { out[l.id] = e.id }
        }
        return out
    }

    static func key(_ name: String) -> String { name.lowercased().trimmingCharacters(in: .whitespaces) }
}
