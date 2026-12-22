import OpenWeightsKit
import SwiftUI

/// The Plan tab (owner, Dec 21: the board + Up next): new things from the assistant, the
/// program as a board of weeks (where you are, what slipped, the effort ahead), then what's
/// next for the coming week, and what plans work around.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @State private var preview: Startable?
    @State private var week: WeekPick?
    /// When Plan was last opened before this visit: plans received after it are marked New.
    @State private var seenBefore = Date.distantFuture
    /// -OpenWeightsShowProgram YES opens the program's weeks (screenshots, debug builds).
    @State private var showProgram = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
                    if isEmpty {
                        PlanEmptyCard()
                    } else {
                        ForEach(model.incomingPrograms) { IncomingProgramCard(record: $0) }
                        if !newPlans.isEmpty {
                            ForEach(Array(newPlans.enumerated()), id: \.element.0.id) { k, entry in
                                PlanCard(heading: k == 0 ? "From your assistant" : nil, plan: entry.0, rows: entry.1) { preview = $0 }
                            }
                        }
                        if let record = model.activeProgram, let p = record.programPlan, let schedule = model.schedule {
                            ProgramBoardCard(program: p, schedule: schedule) { week = WeekPick(monday: $0) }
                        }
                        UpNext(newSince: seenBefore) { preview = $0 }
                        LimitsRow()
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Plan")
            .refreshable { await model.syncNow() }
            .sheet(item: $preview) { StartablePreview(item: $0) }
            .sheet(item: $week) { WeekPager(start: $0.monday) }
            .navigationDestination(isPresented: $showProgram) {
                if let p = model.activeProgram?.programPlan, let s = model.schedule { ProgramDetail(program: p, schedule: s) }
            }
            .task {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "OpenWeightsShowProgram") { try? await Task.sleep(for: .seconds(1)); showProgram = true }
                if let w = UserDefaults.standard.string(forKey: "OpenWeightsShowWeek") { try? await Task.sleep(for: .seconds(1)); week = WeekPick(monday: w) }
                #endif
            }
            .onAppear {
                seenBefore = UserDefaults.standard.object(forKey: "plan.seenAt") as? Date ?? .distantPast
                model.planSeen()
            }
            .onChange(of: model.inbox.count) { if model.tab == .plan { model.planSeen() } }
        }
    }

    var isEmpty: Bool { model.activeProgram == nil && model.incomingPrograms.isEmpty && model.inbox.isEmpty }

    /// Sessions from one-off plans, grouped by plan: those with no day, or a day past what
    /// Up next reaches. A day already gone isn't here: a workout shows as skipped on its day,
    /// and a stretch just goes (never missed).
    var newPlans: [(PlanRecord, [Startable])] {
        let last = model.calendar.adding(days: UpNext.span, to: model.today)
        let open = model.openPlanSessions.filter { s in s.session.date.map { $0 > last } ?? true }
        return model.inbox.compactMap { plan in
            let rows = open.filter { $0.plan?.id == plan.id }
            return rows.isEmpty ? nil : (plan, rows)
        }
    }
}

/// A week picked on the board: its Monday.
struct WeekPick: Identifiable {
    let monday: String
    var id: String { monday }
}

/// The program on a solid card: where you are and how this week went, its name (opens the
/// assistant's note and every week), the board, when it ends.
struct ProgramBoardCard: View {
    @Environment(AppModel.self) private var model
    let program: ProgramPlan
    let schedule: ProgramSchedule
    let openWeek: (String) -> Void
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 24

    var body: some View {
        let start = schedule.entries.first?.date ?? model.today
        let started = model.today >= start
        let week = started ? (schedule.week(containing: model.today) ?? 1) : 0
        let days = model.planDays(from: model.calendar.weekStart(model.today))
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink { ProgramDetail(program: program, schedule: schedule) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if !started {
                        StateLine(lead: "Starts \(model.relativeDay(start).lowercased() == "tomorrow" ? "tomorrow" : model.relativeDay(start))", rest: "\(schedule.weeks) weeks")
                    } else if model.today > (schedule.lastDate ?? start) {
                        StateLine(lead: "Done", rest: "\(model.programDone.count) of \(schedule.entries.count) sessions")
                    } else {
                        let count = WeekList.count(days)
                        StateLine(lead: "Week \(week) of \(schedule.weeks)", rest: count.isEmpty ? nil : count)
                    }
                    HStack(spacing: 10) {
                        Text(program.name).font(.stamped(titleSize)).foregroundStyle(Palette.text)
                            .multilineTextAlignment(.leading).lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.body.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the assistant's note and every week")
            ProgramBoard(program: program, schedule: schedule, open: openWeek)
            if let end = schedule.lastDate.flatMap({ model.calendar.date($0) })?.formatted(.dateTime.month(.abbreviated).day()) {
                Text(model.today > (schedule.lastDate ?? "") ? "Ended \(end)." : "Ends \(end).")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
            }
        }
        .card(padding: 16, radius: 24)
    }
}

/// The program's calendar weeks as rows, Monday to Sunday: each day's session (done, today,
/// planned with its kind, skipped), the week's usual effort on the right. A row opens that
/// week. Long programs show last week to seven ahead.
struct ProgramBoard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let program: ProgramPlan
    let schedule: ProgramSchedule
    let open: (String) -> Void
    @ScaledMetric(relativeTo: .body) private var mark: CGFloat = 28

    /// The Mondays of the calendar weeks the program's sessions fall in.
    var mondays: [String] {
        guard let first = schedule.entries.first?.date, let last = schedule.lastDate else { return [] }
        var out: [String] = [], m = model.calendar.weekStart(first)
        while m <= last { out.append(m); m = model.calendar.adding(days: 7, to: m) }
        return out
    }

    var shown: [String] {
        let all = mondays
        guard all.count > 10, let now = all.firstIndex(of: model.calendar.weekStart(model.today)) else { return all }
        let from = max(0, now - 1)
        return Array(all[from..<min(all.count, from + 8)])
    }

    var body: some View {
        let thisMonday = model.calendar.weekStart(model.today)
        let efforts = mondays.map { schedule.effort(week: number($0)) }
        let showEffort = efforts.contains { $0 != nil }
        let wide = typeSize.isAccessibilitySize
        VStack(spacing: 0) {
            if !wide {
                HStack(spacing: 0) {
                    Text("Wk").frame(width: 30, alignment: .leading)
                    ForEach(0..<7, id: \.self) { i in
                        let day = model.calendar.adding(days: i, to: thisMonday)
                        Text(model.calendar.date(day)?.formatted(.dateTime.weekday(.narrow)) ?? "")
                            .foregroundStyle(day == model.today ? Palette.accentText : Palette.secondary)
                            .fontWeight(day == model.today ? .heavy : .bold)
                            .frame(maxWidth: .infinity)
                    }
                    if showEffort { Text("Effort").frame(width: 60, alignment: .trailing) }
                }
                .font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                .padding(.horizontal, 6).padding(.bottom, 4)
                .accessibilityHidden(true)
            }
            ForEach(shown, id: \.self) { monday in
                let days = model.planDays(from: monday)
                let n = number(monday)
                let current = monday == thisMonday
                Button { open(monday) } label: {
                    Group {
                        if wide { wideRow(n: n, days: days, effort: schedule.effort(week: n), current: current) }
                        else { row(n: n, days: days, effort: showEffort ? schedule.effort(week: n) : nil, showEffort: showEffort, current: current, past: monday < thisMonday) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(n: n, monday: monday, days: days, effort: schedule.effort(week: n), current: current))
                .accessibilityHint("Shows the week")
            }
        }
    }

    func row(n: Int, days: [AppModel.PlanDay], effort: Double?, showEffort: Bool, current: Bool, past: Bool) -> some View {
        HStack(spacing: 0) {
            Text("\(n)").font(.subheadline.weight(.heavy)).monospacedDigit()
                .foregroundStyle(current ? Palette.accentText : past ? Palette.secondary : Palette.text)
                .frame(width: 30, alignment: .leading)
            ForEach(days) { d in
                DayMark.of(d.mark(today: model.today), today: d.day == model.today).view(size: mark, kind: d.kind)
                    .frame(maxWidth: .infinity)
            }
            if showEffort { EffortBar(value: effort, current: current, past: past).frame(width: 60, alignment: .trailing) }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 40)
        .background { if current { Capsule().fill(Palette.raised) } }
    }

    /// The largest text sizes: no grid, one line per week.
    func wideRow(n: Int, days: [AppModel.PlanDay], effort: Double?, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(current ? "Week \(n), this week" : "Week \(n)").font(.headline).foregroundStyle(current ? Palette.accentText : Palette.text)
            Text(summary(days: days, effort: effort)).font(.subheadline).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).padding(.horizontal, 6)
    }

    /// The program week a calendar week is (its first day in the program).
    func number(_ monday: String) -> Int {
        let first = schedule.entries.first?.date ?? monday
        return program.week(of: max(monday, first), calendar: model.calendar)
    }

    /// "3 lifts, 2 runs, a ride, effort 7.5" or "2 of 6 done, 2 runs skipped".
    func summary(days: [AppModel.PlanDay], effort: Double?) -> String {
        let done = days.reduce(0) { $0 + $1.doneWorkouts.count }
        let open = days.flatMap(\.openWorkouts)
        let skipped = days.filter { $0.day < model.today }.flatMap(\.openWorkouts)
        var parts: [String] = []
        if done > 0 || !skipped.isEmpty { parts.append("\(done) of \(done + open.count) done") }
        if !skipped.isEmpty { parts.append(Self.count(skipped.map { $0.startable.session.kind }) + " skipped") }
        else if done == 0 { parts.append(Self.count(open.map { $0.startable.session.kind })) }
        if let effort { parts.append("effort \(TrainingMath.number(effort))") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func spoken(n: Int, monday: String, days: [AppModel.PlanDay], effort: Double?, current: Bool) -> String {
        let head = current ? "This week, week \(n)" : "Week \(n), \(WeekDetail.range(model, monday))"
        var text = head + ", " + summary(days: days, effort: effort)
        if current, let t = days.first(where: { $0.day == model.today })?.openWorkouts.first {
            text += ". Today: \(t.startable.session.name)"
        }
        return text
    }

    /// "3 lifts, 2 runs, a ride".
    static func count(_ kinds: [SessionKind]) -> String {
        var order: [SessionKind] = []
        for k in kinds where !order.contains(k) { order.append(k) }
        return order.map { k in
            let n = kinds.filter { $0 == k }.count
            return n == 1 ? "a \(k.word)" : "\(n) \(k.word)s"
        }.joined(separator: ", ")
    }
}

/// A week's usual effort: a short bar (the climb, and the easy week's dip) and the number.
struct EffortBar: View {
    let value: Double?
    var current = false
    var past = false

    var body: some View {
        HStack(spacing: 6) {
            if let value {
                Capsule().fill(Palette.well).frame(width: 26, height: 6)
                    .overlay(alignment: .leading) {
                        Capsule().fill(current ? Palette.accent : past ? Palette.tertiary : Palette.secondary)
                            .frame(width: max(4, 26 * min(1, max(0, (value - 5) / 3.5))), height: 6)
                    }
                Text(TrainingMath.number(value)).font(.subheadline.weight(.bold)).monospacedDigit()
                    .foregroundStyle(past ? Palette.secondary : Palette.text)
                    .frame(minWidth: 24, alignment: .trailing)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Up next: today's sessions (Start on a workout's row), then the coming week, a thin line
/// where the week turns. Each row says what it is and how long.
struct UpNext: View {
    @Environment(AppModel.self) private var model
    var newSince = Date.distantFuture
    let open: (Startable) -> Void
    /// Days after today it reaches.
    static let span = 7

    struct Item: Identifiable {
        let day: String
        let open: AppModel.PlanDay.Open
        var id: String { open.id }
    }

    var items: [Item] {
        let thisMonday = model.calendar.weekStart(model.today)
        let last = model.calendar.adding(days: Self.span, to: model.today)
        let weeks = model.planDays(from: thisMonday, newSince: newSince) + model.planDays(from: model.calendar.adding(days: 7, to: thisMonday), newSince: newSince)
        return weeks.filter { $0.day >= model.today && $0.day <= last }.flatMap { d in d.open.map { Item(day: d.day, open: $0) } }
    }

    var body: some View {
        let items = self.items
        VStack(alignment: .leading, spacing: Metrics.headingSpacing) {
            GroupHeading("Up next")
            CardGroup {
                if items.isEmpty {
                    CardRow(title: "Nothing planned this week", dim: true, chevron: false)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { k, item in
                    if k > 0, model.calendar.weekStart(item.day) != model.calendar.weekStart(items[k - 1].day) {
                        WeekLine(monday: model.calendar.weekStart(item.day))
                    }
                    row(item)
                }
            }
        }
    }

    @ViewBuilder func row(_ item: Item) -> some View {
        let s = item.open.startable
        let isToday = item.day == model.today
        if s.session.isStretch {
            Button { open(s) } label: {
                CardRow(title: s.session.name, subtitle: (isToday ? "Today, " : "") + s.session.brief) {
                    DayMark.stretchPlanned.view(size: 30).frame(width: 44)
                } trailing: { if item.open.isNew { TapeTag("New") } }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the stretches, with Start")
        } else if isToday, model.activeWorkout == nil {
            // Today: the row opens the session; Start starts it.
            HStack(spacing: 0) {
                Button { open(s) } label: {
                    CardRow(title: s.session.name, subtitle: s.session.brief, bold: true, chevron: false, symbol: s.session.kind.symbol) {
                        DateColumn(day: item.day)
                    } trailing: { EmptyView() }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the session")
                Button("Start") { model.start(s, gym: model.gymFor(session: s.session)) }
                    .buttonStyle(PrimaryButtonStyle(height: 44)).fixedSize()
                    .padding(.trailing, Metrics.rowInset)
                    .accessibilityLabel("Start \(s.session.name)")
            }
        } else {
            Button { open(s) } label: {
                CardRow(title: s.session.name, subtitle: s.session.brief, symbol: s.session.kind.symbol) {
                    DateColumn(day: item.day)
                } trailing: { if item.open.isNew { TapeTag("New") } }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(model.relativeDay(item.day)), \(s.session.name), \(s.session.brief)")
            .accessibilityHint("Shows the session, with Start")
        }
    }
}

/// "Week 3, Dec 21 to 27": where the week turns inside Up next.
struct WeekLine: View {
    @Environment(AppModel.self) private var model
    let monday: String

    var body: some View {
        let n = model.activeProgram?.programPlan.flatMap { p in
            model.schedule.map { s in p.week(of: max(monday, s.entries.first?.date ?? monday), calendar: model.calendar) }
        }
        Text([n.map { "Week \($0)" }, WeekDetail.range(model, monday)].compactMap { $0 }.joined(separator: ", "))
            .font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
            .padding(.horizontal, Metrics.rowInset).padding(.top, 10).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A week picked on the board, in a sheet: swipe for the weeks either side.
struct WeekPager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let start: String
    @State private var monday = ""
    @State private var preview: Startable?

    var mondays: [String] {
        guard let s = model.schedule, let first = s.entries.first?.date, let last = s.lastDate else { return [start] }
        var out: [String] = [], m = model.calendar.weekStart(first)
        while m <= last { out.append(m); m = model.calendar.adding(days: 7, to: m) }
        return out.contains(start) ? out : [start]
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $monday) {
                ForEach(mondays, id: \.self) { m in
                    ScrollView { page(m).padding(.horizontal, 16).padding(.bottom, 24) }
                        .tag(m)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .interactive))
            .screenBackground()
            .navigationTitle(title(monday.isEmpty ? start : monday))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } } }
            .sheet(item: $preview) { StartablePreview(item: $0) }
        }
        .onAppear { monday = start }
    }

    func title(_ m: String) -> String {
        guard let p = model.activeProgram?.programPlan, let s = model.schedule else { return WeekDetail.range(model, m) }
        return "Week \(p.week(of: max(m, s.entries.first?.date ?? m), calendar: model.calendar)), \(WeekDetail.range(model, m))"
    }

    @ViewBuilder func page(_ m: String) -> some View {
        let days = model.planDays(from: m)
        let s = model.schedule
        let n = model.activeProgram?.programPlan.map { $0.week(of: max(m, s?.entries.first?.date ?? m), calendar: model.calendar) }
        let entry = s?.entries.first { $0.week == n }
        VStack(alignment: .leading, spacing: Metrics.groupSpacing) {
            let phase = ProgramPhase.words(entry?.phase ?? "")
            let effort = n.flatMap { s?.effort(week: $0) }.map { "effort \(TrainingMath.number($0))" }
            if phase != nil || effort != nil || entry?.note != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let head = [phase.map { $0.prefix(1).uppercased() + $0.dropFirst() }, effort].compactMap({ $0 }).joined(separator: ", ") as String?, !head.isEmpty {
                        Text(head).font(.headline).foregroundStyle(Palette.secondary)
                    }
                    if let note = entry?.note { Text(note).font(.body).foregroundStyle(Palette.text) }
                }
                .card()
            }
            // How it went, for this week and before; a week ahead needs no count.
            let count = m <= model.calendar.weekStart(model.today) ? WeekList.count(days) : ""
            PlanDayRows(heading: count.isEmpty ? nil : count, days: days) { preview = $0 }
        }
        .padding(.top, 8)
    }
}

/// The assistant's phase names in plain words: "accumulation" is "building".
enum ProgramPhase {
    static func words(_ phase: String) -> String? {
        let p = phase.lowercased().trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return nil }
        if p.contains("accumul") || p.contains("base") || p.contains("hypertroph") { return "building" }
        if p.contains("intensif") { return "harder" }
        if p.contains("deload") { return "easy week" }
        if p.contains("realiz") || p.contains("peak") || p.contains("test") { return "test week" }
        return p
    }
}

/// Injuries and limits shape every plan: how many, and the first two by name. Opens the list.
struct LimitsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let names = model.constraints.map { Self.title($0.description) }
        CardGroup {
            Button { model.openLimits() } label: {
                CardRow(title: names.isEmpty ? "Nothing to plan around" : "Planned around \(names.count) \(names.count == 1 ? "limit" : "limits")",
                        subtitle: names.isEmpty ? nil : Self.list(names))
            }
            .buttonStyle(.plain)
        }
        .accessibilityHint("Opens injuries and limits")
    }

    /// The first sentence, no full stop: "Tennis elbow from climbing".
    static func title(_ text: String) -> String {
        let first = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        return first.trimmingCharacters(in: .whitespaces)
    }

    /// "Tennis elbow from climbing, old left clavicle injury and 6 more"
    static func list(_ names: [String]) -> String {
        let shown = names.prefix(2).enumerated().map { $0.offset == 0 ? $0.element : $0.element.prefix(1).lowercased() + $0.element.dropFirst() }
        let rest = names.count - shown.count
        if rest > 0 { return shown.joined(separator: ", ") + " and \(rest) more" }
        return shown.count == 2 ? shown.joined(separator: " and ") : shown.joined()
    }
}

/// How a week is going, in words.
enum WeekList {
    /// "2 of 6 done", "5 done", or nothing.
    static func count(_ days: [AppModel.PlanDay]) -> String {
        // Workouts only: stretch sessions don't count toward the week.
        let done = days.reduce(0) { $0 + $1.doneWorkouts.count }
        let total = done + days.reduce(0) { $0 + $1.openWorkouts.count }
        if total == 0 { return "" }
        return total > done ? "\(done) of \(total) done" : "\(done) done"
    }
}

/// One calendar week, day by day.
struct WeekDetail: View {
    @Environment(AppModel.self) private var model
    let monday: String
    @State private var preview: Startable?

    var body: some View {
        let days = model.planDays(from: monday)
        ScrollView {
            PlanDayRows(heading: WeekList.count(days), days: days) { preview = $0 }
                .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(Self.range(model, monday))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { StartablePreview(item: $0) }
    }

    /// "Dec 21 to 27", "Dec 28 to Jan 3"
    static func range(_ model: AppModel, _ monday: String) -> String {
        let sunday = model.calendar.adding(days: 6, to: monday)
        guard let a = model.calendar.date(monday), let b = model.calendar.date(sunday) else { return "" }
        let same = Calendar.current.component(.month, from: a) == Calendar.current.component(.month, from: b)
        return a.formatted(.dateTime.month(.abbreviated).day()) + " to " + (same ? b.formatted(.dateTime.day()) : b.formatted(.dateTime.month(.abbreviated).day()))
    }
}

/// A week's seven days as marks: done (cyan tick disc), today (thick cyan ring), planned (ring),
/// skipped (dashed), with the kind of session inside; rest (a dot); a stretch-only day (the
/// stretch figure). The same marks as Plan's board.
struct DayDots: View {
    @Environment(AppModel.self) private var model
    let days: [AppModel.PlanDay]
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 32

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days) { d in
                let today = d.day == model.today
                VStack(spacing: 5) {
                    DayMark.of(d.mark(today: model.today), today: today).view(size: size, kind: d.kind)
                    Text(model.calendar.date(d.day)?.formatted(.dateTime.weekday(.narrow)) ?? "")
                        .font(.caption.weight(today ? .heavy : .semibold))
                        .foregroundStyle(today ? Palette.accentText : Palette.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        // One stop for the week, each day by what it holds.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The week")
        .accessibilityValue(days.map { Self.spoken($0, model: model) }.joined(separator: "; "))
    }

    /// "Tuesday, Run: easy, skipped", "Friday, today, Strength C".
    static func spoken(_ d: AppModel.PlanDay, model: AppModel) -> String {
        let name = model.calendar.date(d.day)?.formatted(.dateTime.weekday(.wide)) ?? d.day
        let today = d.day == model.today
        let mark = d.mark(today: model.today)
        let session = (mark == .done ? d.doneWorkouts.first?.name : d.openWorkouts.first?.startable.session.name)
            ?? d.open.first?.startable.session.name
        let state: String? = switch mark {
        case .done: "done"
        case .missed: "skipped"
        case .planned: today ? nil : "planned"
        case .rest: "rest"
        case .stretched: "stretched"
        case .stretchPlanned: today ? nil : "stretch planned"
        }
        return [name, today ? "today" : nil, session.map(ExerciseName.plain), state].compactMap { $0 }.joined(separator: ", ")
    }
}


/// The days of a week on one card: what you logged (done, with what you did), what's planned,
/// missed, or Rest. Today's open session carries its own Start.
struct PlanDayRows: View {
    @Environment(AppModel.self) private var model
    var heading: String? = nil
    var trailing: String = ""
    let days: [AppModel.PlanDay]
    let open: (Startable) -> Void
    @State private var stats: [String: String] = [:]

    var body: some View {
        CardGroup(heading: heading, trailing: trailing) {
            ForEach(days) { d in
                ForEach(d.done) { s in
                    NavigationLink { SessionDetail(session: s, gymName: model.gyms.first { $0.id == s.gymId }?.name) } label: {
                        // Done late (or early): it shows on its planned day and says when.
                        let when = s.localDate == d.day ? nil : model.calendar.date(s.localDate).map { "Done " + $0.formatted(.dateTime.weekday(.wide)) }
                        CardRow(title: ExerciseName.plain(s.name ?? "Workout"), subtitle: [when, stats[s.id]].compactMap { $0 }.joined(separator: ", ")) {
                            DateColumn(day: d.day)
                        } trailing: { DoneMark() }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue("Done")
                }
                ForEach(d.open) { o in openRow(day: d.day, item: o) }
                if d.done.isEmpty && d.open.isEmpty {
                    CardRow(title: "Rest", dim: true, chevron: false) { DateColumn(day: d.day, dim: true) } trailing: { EmptyView() }
                        .accessibilityElement(children: .combine)
                }
            }
        }
        .task(id: days.flatMap { $0.done.map(\.id) }) {
            stats = model.sessionStatLines(days.flatMap(\.done)).mapValues { $0.replacingOccurrences(of: " · ", with: ", ") }
        }
    }

    @ViewBuilder func openRow(day: String, item: AppModel.PlanDay.Open) -> some View {
        let s = item.startable
        let missed = day < model.today
        if day == model.today, model.activeWorkout == nil {
            // Today: the row opens the session; Start starts it.
            HStack(spacing: 0) {
                Button { open(s) } label: {
                    CardRow(title: s.session.name, subtitle: s.session.brief, bold: true, chevron: false, symbol: s.session.isStretch ? nil : s.session.kind.symbol) {
                        DateColumn(day: day)
                    } trailing: { EmptyView() }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the session")
                Button("Start") { model.start(s, gym: model.gymFor(session: s.session)) }
                    .buttonStyle(PrimaryButtonStyle(height: 44)).fixedSize()
                    .padding(.trailing, Metrics.rowInset)
                    .accessibilityLabel("Start \(s.session.name)")
            }
        } else {
            Button { open(s) } label: {
                CardRow(title: s.session.name, subtitle: missed ? "Skipped" : s.session.brief) {
                    DateColumn(day: day)
                } trailing: {
                    if item.isNew { TapeTag("New") }
                    if s.session.isStretch { DayMark.stretchPlanned.view() }
                    else { (missed ? DayMark.missed : day == model.today ? .today : .planned).view(kind: s.session.kind) }
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(missed ? "Skipped" : "Planned")
            .accessibilityHint("Shows the session, with Start")
        }
    }
}

/// No program and nothing new: the Plan tab is where you connect your assistant.
struct PlanEmptyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "list.bullet.clipboard").font(.title).foregroundStyle(Palette.accentText)
            VStack(alignment: .leading, spacing: 8) {
                Text("No plan yet").font(.title2.weight(.heavy)).foregroundStyle(Palette.text)
                Text("Ask your assistant for a program or a single workout. It shows up here to review, then on Today.")
                    .font(.body).foregroundStyle(Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Copy your connector link.")
                Text("2. In Claude: Settings › Connectors › Add custom connector.")
                Text("3. Ask: \u{201C}Plan my next 4 weeks.\u{201D}")
            }
            .font(.subheadline).foregroundStyle(Palette.text)
            if let url = model.connectorURL {
                CopyButton("Copy connector link", text: url.absoluteString, primary: true, height: 56)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20, radius: 28)
        Button { model.tab = .today } label: { LinkLabel("Or start an empty workout on Today") }
            .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }
}

