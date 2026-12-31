#if DEBUG
import Foundation
import SwiftData

/// Screenshot mode, Debug builds only. Launching with `-shots <screen>` replaces the data with a
/// made-up day and opens one screen, so `.github/workflows/shots.yml` can photograph the app on a
/// simulator. Screens: focus, time, week and history (Time, opened further down), project (a task in one), capture, modes, detail (opens the Evening skincare routine),
/// habit (opens the Water habit), export, day (yesterday, opened to fix), add (adding time by hand), swipe (a row pulled left), undo (a task just deleted). Options: `-shotMode <mode name>` picks the mode
/// on show, `-shotRunning <minutes>` leaves the clock running for that long.
@MainActor
enum Shots {
    private static func arg(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static var screen: String? { arg("-shots") }
    /// `-shotStore 1`: for the App Store's pictures. A full day with no gaps, a list just sorted, and no suggestions waiting.
    static var store: Bool { arg("-shotStore") == "1" }
    /// `-shotEvening 1`: pretend the day has ended (calmer colour, the wrap link).
    static var evening: Bool { arg("-shotEvening") == "1" }
    /// `-shotView <mode name>`: look at this mode while the clock runs in `-shotMode`.
    static var view: String? { arg("-shotView")?.lowercased() }

    /// `-shotSideways 1`: the phone on its side.
    static var sideways: Bool { arg("-shotSideways") == "1" }

    /// `-shotPull 1`: a task pulled to the right, about to start the clock.
    static var pull: Bool { arg("-shotPull") == "1" }

    /// `-shotWords 1`: Quick capture with a day, a repeat and a #project typed.
    static var words: Bool { arg("-shotWords") == "1" }

    /// `-shotFilter <project>`: pick this project's chip. `-shotProject <project>`: the running clock counts toward it.
    /// `-shotAsk 1`: a stretch with no project, for "Was this Website?". `-shotSplit 1`: today's Build split between projects.
    static var filter: String? { arg("-shotFilter")?.lowercased() }

    /// `-shots splash`: the opening. `-shotAt <seconds>` holds it there; without it, it plays.
    static var at: Double? { arg("-shotAt").flatMap(Double.init) }

    /// `-shots fold`: a new phone whose old modes arrive from iCloud after it has made its own.
    /// Stops the app, and so fails the run, if they don't fold together with everything kept.
    private static func fold(_ ctx: ModelContext) {
        func task(_ title: String, _ m: Mode, daysAgo: Double) {
            ctx.insert(TaskItem(modeID: m.id, projectID: nil, title: title, createdAt: .now.addingTimeInterval(-daysAgo * 86400)))
        }
        Store.seedIfNeeded(ctx)
        precondition(Store.modes(ctx).count == 4 && Store.projects(ctx).isEmpty, "a new phone starts with four modes and no projects")
        Store.tidySeeds(ctx)
        precondition(Store.modes(ctx).count == 4, "nothing to fold yet")
        let mine = Store.mode(byName: "Build", ctx)!
        task("Added on the new phone", mine, daysAgo: 0)
        let old = [Mode(name: "Work", colorHex: "#4A4744", order: 0), Mode(name: "Build", colorHex: "#1F9D6B", order: 1),
                   Mode(name: "Study", colorHex: "#9CC3E6", order: 2)]
        old.forEach { ctx.insert($0); task("From the old phone", $0, daysAgo: 30) }
        ctx.insert(Project(modeID: old[1].id, name: "Website", order: 0))
        try? ctx.save()
        Store.tidySeeds(ctx)
        let names = Store.modes(ctx).map(\.name).sorted()
        precondition(names == ["Build", "Study", "Work"], "only your own modes are left: \(names)")
        precondition(Store.mode(byName: "Build", ctx)?.id == old[1].id, "the old one stays")
        precondition(Clock.activeModeID == old[1].id, "the clock follows it")
        let id = old[1].id
        precondition((try? ctx.fetchCount(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == id }))) == 2, "both tasks are kept")
    }

    static func seed(_ ctx: ModelContext) {
        try? ctx.delete(model: TaskItem.self)
        try? ctx.delete(model: Session.self)
        try? ctx.delete(model: Project.self)
        try? ctx.delete(model: Mode.self)
        if screen == "fold" { try? ctx.save(); fold(ctx); return }
        if screen == "grok" {
            GrokLink.shared.keys = [AIKey(id: "shot", label: "Grok", can_read: true, created_at: nil, last_used_at: nil)]
        }

        let work = Mode(name: "Work", colorHex: "#4A4744", order: 0)
        let build = Mode(name: "Build", colorHex: "#2626D1", order: 1)
        let admin = Mode(name: "Admin", colorHex: Palette.orange, order: 2)
        let off = Mode(name: "Off", colorHex: "#C5CDC5", order: 3)
        let modes = [work, build, admin, off]
        modes.forEach(ctx.insert)

        let site = Project(modeID: build.id, name: "Website", goal: "Live by Friday", order: 0)
        let letter = Project(modeID: build.id, name: "Newsletter", order: 1)
        ctx.insert(site)
        ctx.insert(letter)

        let now = Date.now
        var n = 0
        func task(_ m: Mode, _ title: String, _ p: Project? = nil, done: Bool = false, daysAgo: Int = 0) {
            n += 1
            let t = TaskItem(modeID: m.id, projectID: p?.id, title: title,
                             createdAt: now.addingTimeInterval(TimeInterval(n * 60 - 7200 - daysAgo * 86400)))
            if done { t.done = true; t.doneAt = now.addingTimeInterval(-600) }
            ctx.insert(t)
        }
        task(build, "Write the pricing page", site, daysAgo: 1)
        task(build, "Pick three photos for the header", site)
        let picked = TaskItem(modeID: build.id, projectID: nil, title: "Send the invoice", createdAt: now.addingTimeInterval(-86400))
        picked.focusDay = TaskItem.dayKey(now)
        ctx.insert(picked)
        task(build, "Draft issue 12", letter)
        task(build, "Fix the sign-up form", site, done: true)
        task(build, "Reply to Sam about hosting", done: true)
        task(work, "Finish the quarterly review")
        task(work, "Book a room for Thursday")
        task(work, "Read the new brief")
        task(work, "Send notes from Monday", done: true)
        task(admin, "Renew the car registration", daysAgo: 9)
        task(admin, "Clear out the spare room", daysAgo: 12)
        task(admin, "Book the dentist")
        task(admin, "Pay the power bill", done: true)

        // Two routines in Off, with a week of history.
        let cal0 = Calendar.current
        func routine(_ title: String, _ steps: [TaskStep], note: String = "", missed: Set<Int>, tickedToday: Int,
                     habit: Bool = false, target: Int = 0, countToday: Int = 0, doneToday: Bool = false) {
            n += 1
            let t = TaskItem(modeID: off.id, projectID: nil, title: title,
                             createdAt: now.addingTimeInterval(TimeInterval(n * 60 - 20 * 86400)))
            t.steps = steps
            t.note = note
            t.repeatSet = Set(1...7)
            t.isHabit = habit
            t.target = target
            t.origin = title.hasPrefix("Evening") ? "Grok" : ""
            for back in 1...27 where !missed.contains(back) {
                t.setDone(true, on: cal0.date(byAdding: .day, value: -back, to: now)!)
            }
            t.done = false
            t.doneAt = nil
            for s in t.steps(on: now).prefix(tickedToday) { t.toggle(s, on: now) }
            if countToday > 0 { t.addCount(countToday, on: now) }
            if doneToday { t.setDone(true, on: now) }
            ctx.insert(t)
        }
        routine("Morning skincare", [TaskStep(title: "Cleanser"), TaskStep(title: "Vitamin C"), TaskStep(title: "Moisturiser"), TaskStep(title: "Sunscreen")],
                missed: [3, 11, 17], tickedToday: 3, habit: true)
        routine("Water", [], missed: [13, 18, 19, 25], tickedToday: 0, habit: true, target: 8, countToday: 5)
        routine("Vitamins", [], missed: [6, 20], tickedToday: 0, habit: true, doneToday: true)
        routine("Walk", [], missed: [2, 4, 9, 15], tickedToday: 0, habit: true)
        routine("Evening skincare", [TaskStep(title: "Oil cleanser"), TaskStep(title: "Gentle cleanser"),
                                     TaskStep(title: "Retinol", days: [2, 4, 6]), TaskStep(title: "Moisturiser"), TaskStep(title: "Lip balm")],
                note: "Pea-sized retinol. Skip it if your skin feels irritated.", missed: [2, 5], tickedToday: 2)
        task(off, "Call Mum")

        // Sessions: a made-up day, repeated with small changes over the last nine days.
        let cal = Calendar.current
        func session(_ m: Mode, day: Int, _ h: Int, _ min: Int, minutes: Int, _ p: Project? = nil) {
            let d0 = cal.startOfDay(for: cal.date(byAdding: .day, value: -day, to: now)!)
            let start = cal.date(bySettingHour: h, minute: min, second: 0, of: d0)!
            var end = start.addingTimeInterval(TimeInterval(minutes * 60))
            if start >= now.addingTimeInterval(-120) { return }
            if end > now.addingTimeInterval(-60) { end = now.addingTimeInterval(-60) }
            ctx.insert(Session(modeID: m.id, start: start, end: end, projectID: p?.id))
        }
        for day in 0...9 {
            let d = cal.date(byAdding: .day, value: -day, to: now)!
            let wd = cal.component(.weekday, from: d)
            let weekend = wd == 1 || wd == 7
            if !weekend {
                session(work, day: day, 9, (day % 3) * 10, minutes: 130 + (day * 17) % 50)
                session(admin, day: day, 11, 50, minutes: 20 + (day * 7) % 25)
            }
            session(off, day: day, 12, 30, minutes: 40)
            session(build, day: day, 13, 30, minutes: 40 + (day * 23) % 50, site)
            session(build, day: day, 15, 0, minutes: 25, letter)
            if !weekend { session(work, day: day, 15, 30, minutes: 50 + (day * 11) % 40) }
        }
        if store {
            // Runs from 9:00 to 4:40, so the clock on the simulator should be after five.
            try? ctx.save()
            for s in (try? ctx.fetch(FetchDescriptor<Session>())) ?? [] where cal.isDateInToday(s.start) { ctx.delete(s) }
            var at = 9 * 60
            for (m, minutes, p) in [(work, 125, nil), (admin, 30, nil), (off, 45, nil), (build, 95, site), (build, 40, letter), (off, 15, nil), (work, 110, nil)] as [(Mode, Int, Project?)] {
                session(m, day: 0, at / 60, at % 60, minutes: minutes, p)
                at += minutes
            }
        }
        // `-shotUnsure 1`: the clock stopped at the last tap, and the app asks about the time since.
        defer {
            if arg("-shotUnsure") == "1" {
                let p = Unsure.Piece(project: nil, start: now.addingTimeInterval(-4 * 3600), end: now.addingTimeInterval(-1200))
                Clock.unsure = [Unsure(mode: work.id, pieces: [p], counted: false)]
            }
        }
        // `-shotModes <n>`: that many modes in all. `-shotColour <hex>`: the shown mode's colour.
        let more = ["Study", "Family", "Garden", "Music", "Health", "Writing", "Travel"]
        for (i, name) in more.prefix(max((arg("-shotModes").flatMap(Int.init) ?? 4) - 4, 0)).enumerated() {
            ctx.insert(Mode(name: name, colorHex: Palette.swatches[4 + i], order: 4 + i))
        }
        if let hex = arg("-shotColour") { build.colorHex = "#" + hex }
        // `-shotThree 1`: three locked in for today, the first one done. `-shotPicks <n>`: that many picked for tomorrow.
        Store.defaults.removeObject(forKey: DayWrap.wrappedKey)
        func lockIn(_ titles: [String], _ day: String) {
            let all = (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []
            for (i, title) in titles.enumerated() {
                guard let t = all.first(where: { $0.title == title }) else { continue }
                t.focusDay = day
                t.setLock(i + 1, on: day)
            }
        }
        if arg("-shotThree") == "1" { lockIn(["Fix the sign-up form", "Send the invoice", "Finish the quarterly review"], TaskItem.dayKey(DayWrap.day())) }
        if let n = arg("-shotPicks").flatMap(Int.init) {
            lockIn(Array(["Write the pricing page", "Finish the quarterly review", "Book the dentist"].prefix(n)), DayWrap.tomorrowKey())
        }
        // `-shotLater 1`: something that comes back on another day.
        if arg("-shotLater") == "1" {
            let t = TaskItem(modeID: admin.id, projectID: nil, title: "Send the weekly update")
            t.setRepeat([Weekday.of(now) % 7 + 1])
            ctx.insert(t)
        }
        if arg("-shotAsk") == "1" {
            ctx.insert(Session(modeID: build.id, start: now.addingTimeInterval(-3000), end: now.addingTimeInterval(-300)))
        }
        // Further back: a day a mode, for the year in dots.
        let longAgo = min(cal.ordinality(of: .day, in: .year, for: now) ?? 1, 360)
        if longAgo > 11 {
            for day in 10..<longAgo where (day * 7) % 11 != 0 {
                let d = cal.date(byAdding: .day, value: -day, to: now)!
                let wd = cal.component(.weekday, from: d)
                let m: Mode = wd == 1 || wd == 7 ? (day % 3 == 0 ? build : off) : (day % 5 == 0 ? build : day % 7 == 0 ? admin : work)
                session(m, day: day, 10, 0, minutes: 120 + day % 60)
            }
        }
        // A let-go task, for Time › Let go.
        let gone = TaskItem(modeID: admin.id, projectID: nil, title: "Sort the old receipts", createdAt: now.addingTimeInterval(-20 * 86400))
        gone.letGo()
        gone.letGoAt = now.addingTimeInterval(-4 * 86400)
        ctx.insert(gone)
        // `-shotEmpty 1`: clear the shown mode's open tasks, for the empty state.
        if arg("-shotEmpty") == "1" {
            let wantedEmpty = (arg("-shotMode") ?? "Build").lowercased()
            if let m = modes.first(where: { $0.name.lowercased() == wantedEmpty }) {
                let id = m.id
                for t in (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == id && !$0.done }))) ?? [] where !t.isHabit {
                    ctx.delete(t)
                }
            }
        }
        try? ctx.save()

        let planIDs = ((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [])
            .filter { $0.modeID == build.id && !$0.done && !$0.repeats }.prefix(3).map { $0.id.uuidString }
        // Waiting Grok suggestions, so the cards show on the task sheet.
        let review = try? JSONDecoder().decode(Suggestion.Payload.self, from: Data("""
            {"headline":"Build got 9h, most of it after lunch","slipped":"Admin slipped Wednesday to Friday, and the car registration is 9 days old.","change_text":"Start Admin at 9 on weekdays","change":{"type":"auto_switch","payload":{"mode":"Admin","times":[{"time":"09:00","days":"weekdays"}]}}}
            """.utf8))
        GrokLink.shared.suggestions = (arg("-shotReview") == "1" && review != nil ? [
            Suggestion(id: "shot-0", type: "week_review", payload: review!,
                       note: "Twenty minutes first thing clears it before Work takes over.", from_label: "Grok", created_at: nil)] : []) + [
            Suggestion(id: "shot-1", type: "add_tasks",
                       payload: .init(mode: "Build", project: "Website", tasks: ["Write the FAQ", "Compress the hero image"]),
                       note: "Both are small, and the site goes live Friday.", from_label: "Grok", created_at: nil),
            Suggestion(id: "shot-2", type: "plan_day",
                       payload: .init(mode: "Build", task_ids: Array(planIDs)),
                       note: "Your calendar is clear until 2pm, and Build is behind this week.", from_label: "Grok", created_at: nil),
        ]

        if store { GrokLink.shared.suggestions = [] }

        let wanted = (arg("-shotMode") ?? "Build").lowercased()
        Clock.activeModeID = (modes.first { $0.name.lowercased() == wanted } ?? build).id
        Store.defaults.removeObject(forKey: "projectMarks")
        Clock.unsure = []
        Clock.runningSince = nil
        if arg("-shotSplit") == "1" {
            // Through the real clock: Website 30m then Newsletter 20m in one stint, then a second stint that
            // picks up Newsletter by itself, changes to Website a minute in, and back to Newsletter 12 minutes ago.
            for s in (try? ctx.fetch(FetchDescriptor<Session>())) ?? [] where cal.isDateInToday(s.start) && s.modeID == build.id { ctx.delete(s) }
            let ago = { (m: Double) in now.addingTimeInterval(-m * 60) }
            Clock.start(build.id, ctx, from: ago(150))
            Clock.count(site.id, in: build.id, at: ago(149), ctx)
            Clock.count(letter.id, in: build.id, at: ago(120), ctx)
            Clock.pause(ctx, at: ago(100))
            Clock.start(build.id, ctx, from: ago(42))
            Clock.count(site.id, in: build.id, at: ago(41), ctx)
            Clock.count(letter.id, in: build.id, at: ago(12), ctx)
            return
        }
        // `-shotWelcome 1`: a phone that has never run the clock.
        if arg("-shotWelcome") == "1" {
            for t in (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [] { ctx.delete(t) }
            for s in (try? ctx.fetch(FetchDescriptor<Session>())) ?? [] { ctx.delete(s) }
            for p in Store.projects(ctx) { ctx.delete(p) }
            try? ctx.save()
            GrokLink.shared.suggestions = []
            Store.defaults.removeObject(forKey: "clock.ever")
            return
        }
        if let p = arg("-shotProject")?.lowercased(), let project = [site, letter].first(where: { $0.name.lowercased() == p }) {
            Clock.count(project.id, in: project.modeID, ctx)
        }
        if let m = arg("-shotRunning").flatMap(Int.init) {
            Clock.runningSince = now.addingTimeInterval(TimeInterval(-m * 60 - 17))
        } else {
            Clock.runningSince = nil
        }
    }
}
#endif
