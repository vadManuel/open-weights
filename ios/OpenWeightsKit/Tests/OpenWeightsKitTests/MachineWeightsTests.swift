import Foundation
import Testing
@testable import OpenWeightsKit

/// Each machine keeps its own numbers: a kg stack in a pound gym, uneven pins, add-ons,
/// plates on horns, and the cable stack the lat pulldown comes with.
struct MachineWeightsTests {
    let lb = LoadResolver(units: .imperial)

    func gym(_ items: [String], _ machines: [String: MachineWeights], step: Double? = nil) -> Gym {
        Gym(id: "g", name: "Gym", items: items, weights: AvailableWeights(plates: [45, 25, 10, 5], machine_step: step, machines: machines))
    }

    @Test func namedMachinesReplaceTheOldItem() {
        let c = Catalog.shared
        #expect(c.exercise("machine_chest_press")?.equipment == ["chest_press_machine"])
        #expect(c.exercise("iso_lateral_row")?.equipment == ["row_machine"])
        #expect(c.exercise("dip_machine")?.equipment == ["seated_dip_machine"])
        #expect(c.exercise("back_extension")?.equipment == ["back_extension_bench"])
        // The old tick still covers every named machine, so old gyms keep working.
        let old = c.owned(["machines"])
        for id in ["hack_squat_machine", "pec_deck_machine", "assisted_pull_up_machine", "ghd", "back_extension_bench"] {
            #expect(old.contains(id))
        }
        #expect(!c.owned(["chest_press_machine"]).contains("leg_extension_machine"))
        #expect(c.owned(["specialty"]).contains("chains"))
        #expect(c.owned(["strongman_implements"]).contains("atlas_stones"))
    }

    @Test func aMachineWithoutNumbersUsesTheGymStep() {
        let press = Catalog.shared.exercise("machine_chest_press")!
        #expect(lb.implement(for: press, gym: gym(["chest_press_machine"], [:], step: 10)) == .stack(step: 10, max: nil))
        #expect(lb.implement(for: press, gym: gym(["machines"], [:], step: 10)) == .stack(step: 10, max: nil))
        // Even steps in the user's unit stay a plain stack.
        let even = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(step: 5, max: 150)])
        #expect(lb.implement(for: press, gym: even) == .stack(step: 5, max: 150))
    }

    @Test func aKilogramStackInAPoundGym() throws {
        let pulldown = Catalog.shared.exercise("lat_pulldown")!
        let g = gym(["lat_pulldown"], ["lat_pulldown": MachineWeights(unit: "kg", min: 5, step: 5, max: 100, addons: [2.5])])
        guard case let .machine(m) = lb.implement(for: pulldown, gym: g) else { Issue.record("expected a machine stack"); return }
        #expect(m.unit == "kg" && m.pins.first == 5 && m.pins.last == 100 && m.pins.count == 20)
        // 47.5 kg (45 + 2.5) is a real setting; 104.5 lb from an old log rounds onto it.
        let load = lb.round(105, with: .machine(m))
        #expect(m.onStack(load) == 47.5)
        let s = try #require(m.setting(for: load))
        #expect(s.pin == 45 && s.addons == [2.5])
        #expect(LoadResolver.nextLoad(after: load, up: true, implement: .machine(m)).rounded() == 110) // 50 kg
    }

    @Test func anUnevenStack() {
        let abduct = Catalog.shared.exercise("hip_abduction_machine")!
        let g = gym(["hip_abductor_machine"], ["hip_abductor_machine": MachineWeights(values: [10, 15, 25, 35, 45])])
        guard case let .machine(m) = lb.implement(for: abduct, gym: g) else { Issue.record("expected a machine stack"); return }
        #expect(m.loads == [10, 15, 25, 35, 45])
        #expect(lb.round(32, with: .machine(m)) == 25)
        #expect(lb.round(5, with: .machine(m)) == 10)
        #expect(LoadResolver.nextLoad(after: 15, up: true, implement: .machine(m)) == 25)
    }

    @Test func plateLoadedWithAndWithoutTheSled() {
        let press = Catalog.shared.exercise("machine_chest_press")!
        let plates = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(plates: true)])
        #expect(lb.implement(for: press, gym: plates) == .plateLoaded(sled: nil, platePairs: [45, 25, 10, 5]))
        let sled = gym(["chest_press_machine"], ["chest_press_machine": MachineWeights(unit: "kg", plates: true, sled: 20)])
        guard case let .plateLoaded(s?, _) = lb.implement(for: press, gym: sled) else { Issue.record("expected a counted sled"); return }
        #expect(abs(s - 44.09) < 0.01)
        // The leg press loads with plates until it's told it has a stack.
        let leg = Catalog.shared.exercise("leg_press")!
        #expect(lb.implement(for: leg, gym: gym(["leg_press"], [:])) == .plateLoaded(sled: nil, platePairs: [45, 25, 10, 5]))
        #expect(lb.implement(for: leg, gym: gym(["leg_press"], ["leg_press": MachineWeights(plates: false, step: 10)])) == .stack(step: 10, max: nil))
    }

    @Test func theLatPulldownUsesTheCableStackItComesWith() {
        let pulldown = Catalog.shared.exercise("lat_pulldown")!
        let g = gym(["cable_machine"], ["cable_machine": MachineWeights(step: 5, max: 200, stacks: 2)])
        #expect(lb.implement(for: pulldown, gym: g) == .stack(step: 5, max: 200))
    }

    // MARK: The gym editor's stack

    /// The owner's pec deck: lightest 15, 10s, no heaviest set.
    let pecDeck = MachineWeights(min: 15, step: 10)

    @Test func anEvenRunShowsEveryPin() {
        #expect(pecDeck.evenRun(defaultStep: 10) == (15, 10, 205))
        #expect(pecDeck.ladder(defaultStep: 10) == pecDeck.pins(defaultStep: 10))
        #expect(pecDeck.ladder(defaultStep: 10).prefix(3) == [15, 25, 35])
        // Pins the assistant wrote: the run is read off them.
        let odd = MachineWeights(values: [10, 17.5, 25, 32.5, 45])
        #expect(odd.evenRun(defaultStep: 10) == (10, 7.5, 45))
        #expect(odd.ladder(defaultStep: 10) == [10, 17.5, 25, 32.5, 40])
    }

    @Test func addingAnOddPinMakesTheStackUneven() {
        let m = pecDeck.togglingPin(17.5, defaultStep: 10)
        #expect(m.values?.prefix(3) == [15, 17.5, 25])
        #expect(m.values?.count == 21)
        // Lightest and Step stay what they were.
        #expect(m.min == 15 && m.step == 10)
        // Taking it off again: back to the even run, nothing else stored.
        #expect(m.togglingPin(17.5, defaultStep: 10) == pecDeck)
    }

    @Test func takingAPinOffAndPuttingItBack() {
        let m = pecDeck.togglingPin(45, defaultStep: 10)
        #expect(m.values?.contains(45) == false)
        #expect(m.ladder(defaultStep: 10).contains(45)) // still shown, as missing
        #expect(m.togglingPin(45, defaultStep: 10) == pecDeck)
        // The heaviest off the top: the run just ends lower.
        let top = pecDeck.togglingPin(205, defaultStep: 10)
        #expect(top == MachineWeights(min: 15, step: 10, max: 195))
        // The last pin can't come off.
        let one = MachineWeights(values: [20])
        #expect(one.togglingPin(20, defaultStep: 10) == one)
    }

    @Test func typingEveryPinOfAnUnevenStack() {
        // 10, 17.5, 25, 32.5 then 45: a stack that's no even run.
        let m = MachineWeights().settingPins([45, 10, 17.5, 25, 32.5, 17.5], defaultStep: 10)
        #expect(m.values == [10, 17.5, 25, 32.5, 45])
        #expect(m.pins(defaultStep: 10) == [10, 17.5, 25, 32.5, 45])
        // An even list is kept as its run.
        #expect(MachineWeights().settingPins([10, 17.5, 25, 32.5], defaultStep: 10) == MachineWeights(min: 10, step: 7.5, max: 32.5))
        #expect(MachineWeights().settingPins([10, 20, 30], defaultStep: 10) == MachineWeights(max: 30))
    }

    @Test func changingTheRunKeepsAddedPins() {
        let m = pecDeck.togglingPin(17.5, defaultStep: 10).settingRun(\.max, to: 95, defaultStep: 10)
        #expect(m.pins(defaultStep: 10) == [15, 17.5, 25, 35, 45, 55, 65, 75, 85, 95])
        // Typing through a smaller number on the way ("1" before "195") loses nothing added.
        let typed = m.settingRun(\.max, to: 1, defaultStep: 10).settingRun(\.max, to: 195, defaultStep: 10)
        #expect(typed.pins(defaultStep: 10).contains(17.5) && typed.pins(defaultStep: 10).last == 195)
        // A list read off the pins keeps its run when one number changes.
        let odd = MachineWeights(values: [10, 17.5, 25, 32.5]).settingRun(\.max, to: 47.5, defaultStep: 10)
        #expect(odd == MachineWeights(min: 10, step: 7.5, max: 47.5))
        #expect(odd.pins(defaultStep: 10) == [10, 17.5, 25, 32.5, 40, 47.5])
        // Zero or nothing clears the number.
        #expect(pecDeck.settingRun(\.min, to: 0, defaultStep: 10) == MachineWeights(step: 10))
    }

    @Test func anUnevenStackSavesAndLoadsBack() throws {
        let db = try AppDatabase.inMemory()
        let stack = MachineWeights(unit: "kg", min: 10, step: 7.5, values: [10, 17.5, 25, 32.5, 45], addons: [1.25],
                                   others: [MachineWeights(min: 15, step: 10, name: "By the window")])
        let g = gym(["row_machine"], ["row_machine": stack])
        try db.writer.write { try g.save($0) }
        let back = try #require(try db.writer.read { try Gym.fetchOne($0, key: "g") })
        #expect(back.weights?.machines?["row_machine"] == stack)
        // And through JSON, as the snapshot and the assistant see it.
        let json = try JSONEncoder().encode(g.weights)
        #expect(try JSONDecoder().decode(AvailableWeights.self, from: json).machines?["row_machine"] == stack)
    }

    @Test func theResolverPicksFromTheListedPins() {
        let row = Catalog.shared.exercise("iso_lateral_row")!
        let uneven = pecDeck.togglingPin(17.5, defaultStep: 10).togglingPin(45, defaultStep: 10)
        let g = gym(["row_machine"], ["row_machine": uneven], step: 10)
        guard case let .machine(m) = lb.implement(for: row, gym: g) else { Issue.record("expected a machine stack"); return }
        #expect(m.loads.prefix(4) == [15, 17.5, 25, 35])
        #expect(lb.round(20, with: .machine(m)) == 17.5)
        #expect(lb.round(50, with: .machine(m)) == 35) // 45 is off the stack
        #expect(lb.round(5, with: .machine(m)) == 15)
        // The owner's pec deck as saved: 15, 25, 35… not the gym's plain 10s.
        let deck = Catalog.shared.exercise("pec_deck")!
        guard case let .machine(d) = lb.implement(for: deck, gym: gym(["pec_deck_machine"], ["pec_deck_machine": pecDeck], step: 10)) else {
            Issue.record("expected a machine stack"); return
        }
        #expect(lb.round(50, with: .machine(d)) == 45)
    }

    @Test func assistantWeightsMergeMachineByMachine() {
        let a = AvailableWeights(machines: ["lat_pulldown": MachineWeights(unit: "kg", step: 5)])
        let b = AvailableWeights(smith_bar: 15, machines: ["pec_deck_machine": MachineWeights(unit: "kg", step: 5)])
        let out = InboxApplier.merge(a, b)
        #expect(out.machines?.keys.sorted() == ["lat_pulldown", "pec_deck_machine"])
        #expect(out.smith_bar == 15)
    }
}
