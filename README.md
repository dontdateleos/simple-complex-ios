# Dot Points (iOS)

A native SwiftUI version of the Dot Points prototype: switch between modes (Work, Build, Admin, Off), keep a task list for each, and let the clock show where your time went.

Needs iOS 26 and Xcode 26.

## Get it running

1. Install XcodeGen, which turns `project.yml` into an Xcode project:
   `brew install xcodegen`
2. In this folder, run `xcodegen generate`. Then open `SimpleComplex.xcodeproj`.
3. In Xcode, select the **SimpleComplex** target → Signing & Capabilities → choose your Team. Do the same for **SimpleComplexWidgets**.
   - If `com.jordandf.simplecomplex` or the app group `group.com.jordandf.simplecomplex` is taken, change them in `project.yml`, in `Store.appGroup` (Shared/Store.swift), and in both entitlements, then run `xcodegen generate` again.
4. Run it on your iPhone. Live Activities, Focus Filters and Apple Intelligence don't work fully in the simulator.

## What's in it

| | |
|---|---|
| **Focus screen** | The mode's colour fills the top half, with a drifting blob (faster while the clock runs), a big timer, a "60m block" pill, play/pause, and ringed mode dots. Tap a dot or swipe sideways to switch. Tasks sit on the sheet below. |
| **Project time** | Pick a project's chip, then **Count time here**. The timer and block carry on; only the time underneath is split. A mode picks up its last project next time. If you ticked one project's tasks in a stretch with no project, the app asks "Was this …?". Time shows each mode split into its projects. |
| **Sideways** | Turn the phone and it becomes a desk clock: the time, your top task and the mode dots, with the mode's colour crossing the screen as the block runs. The screen stays on while it runs. |
| **Rings** | Each dot's ring fills with today's time in that mode, toward its daily target or your block. |
| **Tasks** | Tap the circle to tick, tap the text to edit, swipe left to move or delete, hold and drag to reorder. Pull one to the right to start the clock on it. A tick, a move, a delete and Let go can all be undone for a few seconds. Done tasks stay until midnight, then live on in History. |
| **Habits** | A pill each, on every mode. Tap to log one. Finished ones fold into "2 done". |
| **Day wrap** | In the evening: how the day went, then lock in tomorrow's three. Tap a leftover to pick it, or type one. The next day they lead their lists, and a card brings up each in turn: **Start** moves the clock to it, then **Done**. Everything else can go to tomorrow or be let go. |
| **Cards** | The day's three, wrapping up the day, "Was this …?", Grok's suggestions and the week's recap share one card at a time above the tasks. Swipe for the next. |
| **Quick capture** | **+** at the top. One task per line. Headings like `Admin:` send the lines below to that mode. With Apple Intelligence, **Sort** puts each task into the right mode and project on the device, and you can tap a row to move it before adding. A day, a repeat or a project at the end of a line is picked out: "tomorrow", "every Sunday", "#Website". |
| **Time & history** | Tap the handle or **Time and history ↑**: today's strip and totals, sessions you can fix, delete or add, this week, the weekly recap (shareable), and every past day, filterable by mode; tap a day to fix its times. **Export** makes a CSV of your sessions. |
| **Modes** | ••• : name, colour, projects with goals, an optional daily target, and auto-switch times. |
| **Deleted modes** | A deleted mode is hidden: its open tasks go, and past time keeps its name and colour. **Counts as time off** decides whether a mode's time is off, whatever it's called. |
| **Auto-switch** | At each time, the app switches mode and starts the clock. Closed, a notification offers it instead. Opened within the hour, it catches up. To switch with the app closed and no tap, use a Focus (below). |

## iOS integrations

- **Focus Filter (the app follows your Focus).** Settings → Focus → Work → Focus Filters → Add Filter → Dot Points → pick Work. When that Focus turns on (by schedule, location or by hand), the app switches mode and starts the clock, even if it's closed. Apple doesn't let apps turn a Focus on themselves, so this way round is the reliable one.
- **Siri, Spotlight and Shortcuts.** Works with no setup: "Start Build in Dot Points", "Start the Dot Points clock", "Pause Dot Points", "Add a task to Dot Points". All are Shortcuts actions too. For example, a shortcut that runs *Set Focus → Work* and then *Start mode → Work* can go on your Action button.
- **Home Screen widget.** Small: mode, timer or today's time, ring, play/pause. Medium: also all your modes, and tapping one switches. Lock Screen: a ring gauge or the timer.
- **Controls.** For Control Center, the Lock Screen and the Action button: the clock, one mode, and Add task.
- **Live Activity.** While the clock runs, the mode colour and timer show on the Lock Screen and in the Dynamic Island, with a pause button.
- **Link.** `simplecomplex://mode/build` switches to Build and starts the clock (useful in Shortcuts automations).

## Files

- `Shared/`: compiled into both the app and the widget. Models (SwiftData), the shared store (app group), the clock (state, sessions, auto-switch, Live Activity), App Intents, colours.
- `App/`: screens, plus the Focus Filter, Siri phrases and the Apple Intelligence sorter.
- `Widgets/`: the Home/Lock Screen widget and the Live Activity.
- `Watch/`, `WatchWidgets/`, `WatchShared/`: the watch app and its complications.
- `Tests/`: the clock, the calendar, the watch and habits. They run on every push.
- `cloudkit/schema.py`: works out iCloud's fields from `Models.swift`.

## iCloud backup

Backup works in TestFlight and the App Store only once iCloud's production side knows the app's record types. After adding a field to `Models.swift`:

1. Make a management token in CloudKit Console (your name → Settings → Tokens) and save it as the repository secret `CLOUDKIT_MANAGEMENT_TOKEN`. Once only.
2. Push a commit with `[icloud]` in its message. The iCloud schema workflow loads what's missing into the development side.
3. In CloudKit Console, press **Deploy Schema Changes**.

Fields can be added but never removed.

## Not done yet

- A share extension, so you can share straight from Grok. For now, copy and paste into Capture, or use the *Add task* Shortcuts action from the share sheet.
- Quieting apps while a mode runs (`App/QuietApps.swift`). It's written but switched off: Apple has to approve Family Controls for the app first. The file says what to turn on.

## Name

The app is Dot Points (it was simple complex, then briefly Blocked Out). On the App Store it is "Dot Points: Focus Day Planner". The icon is the fan, five petals, cream on black. Identifiers keep the old name: the bundle id `com.jordandf.simplecomplex`, the app group, the targets and the `sc_` database names.

The app opens on `App/Splash.swift`: on black, a dot for each mode lands in a row, they close up into the full stop of the name, then the colour of the mode you're in fills the screen from it. A tap skips it and it stands still under Reduce Motion. `-shots splash -shotAt 0.7` holds it at a moment.
