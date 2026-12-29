import Foundation
import SwiftData

/// One database shared by the app and the widget through the app group.
enum Store {
    static let appGroup = "group.com.jordandf.simplecomplex"

    static let cloudContainer = "iCloud.com.jordandf.simplecomplex"

    /// Whether the store opened with iCloud behind it, rather than falling back to this phone only.
    nonisolated(unsafe) private(set) static var syncs = false

    /// The app keeps the store in iCloud (private database), so a new phone picks everything up.
    /// The widget opens the same file without syncing; the app sends its changes up next time it runs.
    static let container: ModelContainer = {
        let schema = Schema([Mode.self, Project.self, TaskItem.self, Session.self])
        let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
        var configs: [ModelConfiguration] = []
        if !isExtension {
            configs.append(ModelConfiguration(schema: schema, groupContainer: .identifier(appGroup), cloudKitDatabase: .private(cloudContainer)))
        }
        configs.append(ModelConfiguration(schema: schema, groupContainer: .identifier(appGroup), cloudKitDatabase: .none))
        for config in configs {
            if let c = try? ModelContainer(for: schema, configurations: config) {
                syncs = !isExtension && configs.count == 2 && config.cloudKitContainerIdentifier != nil
                return c
            }
        }
        // Fall back to a local store rather than crash if the group container is unavailable.
        return try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none))
    }()

    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    @MainActor
    static func seedIfNeeded(_ ctx: ModelContext) {
        let count = (try? ctx.fetchCount(FetchDescriptor<Mode>())) ?? 0
        if count > 0 {
            // Two phones can each delete what the other kept. There's always one mode.
            if modes(ctx).isEmpty, let first = everyMode(ctx).first { first.isGone = false; try? ctx.save() }
            return
        }
        let work = Mode(name: "Work", colorHex: "#4A4744", order: 0)
        let build = Mode(name: "Build", colorHex: "#2626D1", order: 1)
        let admin = Mode(name: "Admin", colorHex: Palette.orange, order: 2)
        let off = Mode(name: "Off", colorHex: "#C5CDC5", order: 3)
        [work, build, admin, off].forEach(ctx.insert)
        try? ctx.save()
        Clock.activeModeID = build.id
        // Remembered, in case your own modes are still on their way from iCloud.
        defaults.set([work, build, admin, off].map(\.id.uuidString), forKey: "seed.modes")
        defaults.set(Date.now.timeIntervalSince1970, forKey: "seed.at")
    }

    /// On a new phone the starting modes are made before iCloud brings yours, which leaves two of each.
    /// Once yours arrive, move anything done in a starting mode to your own of the same name and take the spare away.
    @MainActor
    static func tidySeeds(_ ctx: ModelContext) {
        // Build 24 kept them under "starters", with no time.
        if let old = defaults.stringArray(forKey: "starters") {
            if defaults.object(forKey: "seed.modes") == nil && !old.isEmpty {
                defaults.set(old, forKey: "seed.modes")
                defaults.set(Date.now.timeIntervalSince1970, forKey: "seed.at")
                defaults.set(true, forKey: "seed.guess")
            }
            defaults.removeObject(forKey: "starters")
        }
        let ids = Set((defaults.stringArray(forKey: "seed.modes") ?? []).compactMap(UUID.init(uuidString:)))
        guard !ids.isEmpty else { return }
        let seededAt = Date(timeIntervalSince1970: defaults.double(forKey: "seed.at"))
        // iCloud has had two weeks: whatever's here is yours.
        if Date.now.timeIntervalSince(seededAt) > 14 * 86400 { defaults.removeObject(forKey: "seed.modes"); return }

        let all = modes(ctx)
        let seeds = all.filter { ids.contains($0.id) }, yours = all.filter { !ids.contains($0.id) }
        guard !seeds.isEmpty, !yours.isEmpty else { return }
        let tasks = (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []
        let sessions = (try? ctx.fetch(FetchDescriptor<Session>())) ?? []
        // When a mode was first used, then its id, so two phones set up together agree on which one stays.
        let since = { (m: Mode) -> Date in
            (tasks.filter { $0.modeID == m.id }.map(\.createdAt) + sessions.filter { $0.modeID == m.id }.map(\.start)).min() ?? .distantFuture
        }
        let first = { (a: Mode, b: Mode) -> Bool in
            let x = since(a), y = since(b)
            return x < y || (x == y && a.id.uuidString < b.id.uuidString)
        }
        let named = seeds.compactMap { s in
            yours.filter { $0.name.caseInsensitiveCompare(s.name) == .orderedSame }.min(by: first).map { (s, $0) }
        }
        // Anything older than this install can only have come from iCloud. So can two modes with the same names
        // (one could be you, halfway through typing a new mode's name).
        let before = seededAt.addingTimeInterval(-86400)
        let synced = !defaults.bool(forKey: "seed.guess") && (((try? ctx.fetchCount(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.createdAt < before }))) ?? 0) > 0
            || ((try? ctx.fetchCount(FetchDescriptor<Session>(predicate: #Predicate { $0.end < before }))) ?? 0) > 0)
        guard synced || named.count >= 2 else { return }
        // With no old data, both sets may be starting modes, each on its own phone: only the later one goes.
        let twins = named.filter { synced || first($0.1, $0.0) }
        for (seed, twin) in twins {
            for p in projects(ctx) where p.modeID == seed.id {
                let match = projects(ctx).first { $0.modeID == twin.id && $0.name.caseInsensitiveCompare(p.name) == .orderedSame }
                let used = tasks.contains { $0.projectID == p.id } || sessions.contains { $0.projectID == p.id } || Clock.projectID == p.id
                if match == nil && used { p.modeID = twin.id; continue }
                if let match {
                    for t in tasks where t.projectID == p.id { t.projectID = match.id }
                    for s in sessions where s.projectID == p.id { s.projectID = match.id }
                }
                Clock.forget(project: p.id, ctx)
                ctx.delete(p)
            }
            for t in tasks where t.modeID == seed.id { t.modeID = twin.id }
            for s in sessions where s.modeID == seed.id { s.modeID = twin.id }
            if Clock.activeModeID == seed.id { Clock.activeModeID = twin.id }
            if Clock.unsure.contains(where: { $0.mode == seed.id }) {
                Clock.unsure = Clock.unsure.map { var u = $0; if u.mode == seed.id { u.mode = twin.id }; return u }
            }
            ctx.delete(seed)
        }
        // A starting mode you renamed or removed long ago has no match. It goes too, if it was never used.
        if synced {
            for seed in seeds where !named.contains(where: { $0.0.id == seed.id }) {
                guard ["Work", "Build", "Admin", "Off"].contains(seed.name),
                      !tasks.contains(where: { $0.modeID == seed.id }), !sessions.contains(where: { $0.modeID == seed.id }),
                      !(Clock.isRunning && Clock.activeModeID == seed.id) else { continue }
                for p in projects(ctx) where p.modeID == seed.id { ctx.delete(p) }
                if Clock.activeModeID == seed.id { Clock.activeModeID = yours.first?.id }
                ctx.delete(seed)
            }
        }
        try? ctx.save()
        Clock.changed(ctx)
    }

    /// Modes whose time counts as off, including ones since deleted.
    @MainActor
    static func restIDs(_ modes: [Mode]) -> Set<UUID> {
        Set(modes.filter(\.isRest).map(\.id)).union((defaults.stringArray(forKey: "restDeleted") ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// One-time move of modes off the retired colours.
    @MainActor
    static func migratePalette(_ ctx: ModelContext) {
        guard !defaults.bool(forKey: "palette.v2") else { return }
        for m in modes(ctx) where Palette.retired.contains(m.colorHex.uppercased()) {
            m.colorHex = Palette.nearestNew(to: m.colorHex)
        }
        try? ctx.save()
        defaults.set(true, forKey: "palette.v2")
        Clock.changed(ctx)
    }

    /// One-time move of modes off the old salmon and onto the studio's orange.
    @MainActor
    static func migrateOrange(_ ctx: ModelContext) {
        guard !defaults.bool(forKey: "palette.v3") else { return }
        for m in modes(ctx) where m.colorHex.uppercased() == Palette.salmon { m.colorHex = Palette.orange }
        try? ctx.save()
        defaults.set(true, forKey: "palette.v3")
        Clock.changed(ctx)
    }

    @MainActor
    static func modes(_ ctx: ModelContext) -> [Mode] { everyMode(ctx).filter { !$0.isGone } }

    /// With the deleted ones, for naming and colouring past time.
    @MainActor
    static func everyMode(_ ctx: ModelContext) -> [Mode] {
        (try? ctx.fetch(FetchDescriptor<Mode>(sortBy: [SortDescriptor(\.order)]))) ?? []
    }

    @MainActor
    static func mode(_ id: UUID?, _ ctx: ModelContext) -> Mode? {
        guard let id else { return nil }
        var d = FetchDescriptor<Mode>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return (try? ctx.fetch(d).first).flatMap { $0.isGone ? nil : $0 }
    }

    /// A mode deleted on another phone: move the clock off it, and anything added to it since then to one you still have.
    @MainActor
    static func leaveGoneModes(_ ctx: ModelContext) {
        let gone = Set(everyMode(ctx).filter(\.isGone).map(\.id))
        guard !gone.isEmpty, let other = modes(ctx).first?.id else { return }
        if let active = Clock.activeModeID, gone.contains(active) {
            Clock.endSession(ctx)
            Clock.activeModeID = other
            Clock.changed(ctx)
        }
        let lost = ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { !$0.done }))) ?? []).filter { gone.contains($0.modeID) }
        guard !lost.isEmpty else { return }
        for t in lost { t.modeID = other; t.projectID = nil }
        try? ctx.save()
    }

    /// A mode by its name (any letter case) or its id.
    @MainActor
    static func mode(byName name: String?, _ ctx: ModelContext) -> Mode? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return modes(ctx).first { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Delete a mode with its open tasks. It's only hidden, so past time keeps its name, colour and projects.
    /// Habits stay, as they belong to every mode.
    /// The last mode can't go.
    @MainActor
    static func deleteMode(_ m: Mode, _ ctx: ModelContext) {
        let id = m.id
        guard let other = modes(ctx).first(where: { $0.id != id })?.id else { return }
        if Clock.activeModeID == id {
            Clock.endSession(ctx)
            Clock.activeModeID = other
        }
        if m.isRest { defaults.set((defaults.stringArray(forKey: "restDeleted") ?? []) + [id.uuidString], forKey: "restDeleted") }
        for h in (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == id && $0.isHabit }))) ?? [] {
            h.modeID = other
            h.projectID = nil
        }
        // Repeating ones go even when ticked, or they'd turn up in another mode tomorrow.
        // Saved first: the line below works on what's stored, not on changes still waiting.
        try? ctx.save()
        try? ctx.delete(model: TaskItem.self, where: #Predicate { $0.modeID == id && !$0.isHabit && (!$0.done || $0.letGoAt != nil || $0.repeatDays != "") })
        m.isGone = true
        try? ctx.save()
        Clock.changed(ctx)
    }

    @MainActor
    static func projects(_ ctx: ModelContext) -> [Project] {
        (try? ctx.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.order)]))) ?? []
    }
}
