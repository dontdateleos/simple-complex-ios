import Foundation
import SwiftData

/// One database shared by the app and the widget through the app group.
enum Store {
    static let appGroup = "group.com.jordandf.simplecomplex"

    static let cloudContainer = "iCloud.com.jordandf.simplecomplex"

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
            if let c = try? ModelContainer(for: schema, configurations: config) { return c }
        }
        // Fall back to a local store rather than crash if the group container is unavailable.
        return try! ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none))
    }()

    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    @MainActor
    static func seedIfNeeded(_ ctx: ModelContext) {
        let count = (try? ctx.fetchCount(FetchDescriptor<Mode>())) ?? 0
        guard count == 0 else { return }
        let work = Mode(name: "Work", colorHex: "#4A4744", order: 0)
        let build = Mode(name: "Build", colorHex: "#2626D1", order: 1)
        let admin = Mode(name: "Admin", colorHex: Palette.orange, order: 2)
        let off = Mode(name: "Off", colorHex: "#C5CDC5", order: 3)
        [work, build, admin, off].forEach(ctx.insert)
        ctx.insert(Project(modeID: build.id, name: "Uptempo", goal: "New Year 2027 launch", order: 0))
        ctx.insert(Project(modeID: build.id, name: "Print Run", order: 1))
        try? ctx.save()
        Clock.activeModeID = build.id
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
    static func modes(_ ctx: ModelContext) -> [Mode] {
        (try? ctx.fetch(FetchDescriptor<Mode>(sortBy: [SortDescriptor(\.order)]))) ?? []
    }

    @MainActor
    static func mode(_ id: UUID?, _ ctx: ModelContext) -> Mode? {
        guard let id else { return nil }
        var d = FetchDescriptor<Mode>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }

    /// A mode by its name (any letter case) or its id.
    @MainActor
    static func mode(byName name: String?, _ ctx: ModelContext) -> Mode? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return modes(ctx).first { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Delete a mode with its tasks and projects. Past time stays in the history.
    @MainActor
    static func deleteMode(_ m: Mode, _ ctx: ModelContext) {
        let id = m.id
        if Clock.activeModeID == id {
            Clock.endSession(ctx)
            Clock.activeModeID = modes(ctx).first { $0.id != id }?.id
        }
        try? ctx.delete(model: TaskItem.self, where: #Predicate { $0.modeID == id })
        try? ctx.delete(model: Project.self, where: #Predicate { $0.modeID == id })
        ctx.delete(m)
        try? ctx.save()
        Clock.changed(ctx)
    }

    @MainActor
    static func projects(_ ctx: ModelContext) -> [Project] {
        (try? ctx.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.order)]))) ?? []
    }
}
