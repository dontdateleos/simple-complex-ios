import SwiftUI
import SwiftData
import CoreLocation
import MapKit
import UserNotifications

/// A place that switches mode: arrive and the clock starts in its mode; leave and it stops.
struct Place: Codable, Hashable, Identifiable {
    enum When: String, Codable, CaseIterable, Identifiable {
        case always, workHours, evening
        var id: String { rawValue }
        var label: String {
            switch self {
            case .always: "Any time"
            case .workHours: "Weekdays, 8am–6pm"
            case .evening: "After the day ends"
            }
        }
    }

    var id = UUID()
    var name: String
    var lat: Double
    var lon: Double
    var radius: Double = 150
    var modeID: UUID
    var when: When = .always

    var center: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    @MainActor func applies(at date: Date = .now) -> Bool {
        switch when {
        case .always: return true
        case .evening: return DayWrap.isEvening(date)
        case .workHours:
            let c = Calendar.current.dateComponents([.weekday, .hour], from: date)
            return (2...6).contains(c.weekday ?? 1) && (8..<18).contains(c.hour ?? 0)
        }
    }
}

/// Watches the places with iOS region monitoring, which wakes the app on arrival or departure, even when closed.
@MainActor
final class Places: NSObject, CLLocationManagerDelegate {
    static let shared = Places()
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation?, Never>?
    private var d: UserDefaults { Store.defaults }

    var list: [Place] {
        get { (try? JSONDecoder().decode([Place].self, from: d.data(forKey: "places") ?? Data())) ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "places"); sync() }
    }

    /// The place whose arrival started the clock, so leaving it can stop the clock again.
    private var arrivedAt: String? {
        get { d.string(forKey: "places.arrived") }
        set { d.set(newValue, forKey: "places.arrived") }
    }

    override init() {
        super.init()
        manager.delegate = self
    }

    /// Called at launch, so region events that woke the app are delivered.
    func start() { sync() }

    var status: CLAuthorizationStatus { manager.authorizationStatus }

    func askAlways() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else { manager.requestAlwaysAuthorization() }
    }

    /// Monitor exactly the saved places (iOS allows 20 per app).
    func sync() {
        let places = list
        for r in manager.monitoredRegions where !places.contains(where: { $0.id.uuidString == r.identifier }) {
            manager.stopMonitoring(for: r)
        }
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        for p in places.prefix(20) {
            let r = CLCircularRegion(center: p.center, radius: min(p.radius, manager.maximumRegionMonitoringDistance), identifier: p.id.uuidString)
            r.notifyOnEntry = true
            r.notifyOnExit = true
            manager.startMonitoring(for: r)
        }
    }

    /// Where the phone is now, for "Add where I am".
    func here() async -> CLLocation? {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        return await withCheckedContinuation { c in
            waiting?.resume(returning: nil)
            waiting = c
            manager.requestLocation()
        }
    }

    // MARK: Delegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.waiting?.resume(returning: loc); self.waiting = nil }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.waiting?.resume(returning: nil); self.waiting = nil }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            // After "While using", ask once more for "Always", which arriving needs when the app is closed.
            if s == .authorizedWhenInUse && !self.list.isEmpty { self.manager.requestAlwaysAuthorization() }
            self.sync()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        Task { @MainActor in self.arrived(id) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        Task { @MainActor in self.left(id) }
    }

    private func arrived(_ id: String) {
        guard let p = list.first(where: { $0.id.uuidString == id }), p.applies() else { return }
        let ctx = ModelContext(Store.container)
        guard let m = Store.mode(p.modeID, ctx) else { return }
        Clock.settle(ctx)
        // Already running there: leaving still stops it.
        arrivedAt = id
        if Clock.isRunning && Clock.activeModeID == m.id { return }
        Clock.start(m.id, ctx)
        tell("\(p.name): switched to \(m.name)", "The clock's running in \(m.name).")
        Nudges.reschedule(ctx)
    }

    private func left(_ id: String) {
        guard arrivedAt == id, let p = list.first(where: { $0.id.uuidString == id }) else { return }
        arrivedAt = nil
        let ctx = ModelContext(Store.container)
        // Being there is reason enough to count it, tap or no tap.
        Clock.settle(ctx, stopping: true)
        guard Clock.isRunning, Clock.activeModeID == p.modeID else { return }
        Clock.pause(ctx)
        tell("Left \(p.name)", "Stopped the clock in \(Store.mode(p.modeID, ctx)?.name ?? "that mode").")
        Nudges.reschedule(ctx)
    }

    private func tell(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "place", content: c, trigger: nil))
    }
}

/// Settings › Places.
struct PlacesPage: View {
    @Environment(\.modelContext) private var ctx
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @State private var places = Places.shared.list
    @State private var naming: CLLocation?
    @State private var newName = ""
    @State private var finding = false
    @State private var failed = false
    @State private var status = Places.shared.status

    var body: some View {
        List {
            Section {
                Text("Arrive somewhere and the clock starts in its mode. Leave, and it stops. Works with the app closed.")
                    .font(.subheadline).foregroundStyle(Color.mute)
            }
            if status == .denied || status == .restricted {
                Section { SettingsLine(text: "Location is off for Dot Points, so a place can't switch anything.") }
            } else if status == .authorizedWhenInUse && !places.isEmpty {
                Section { SettingsLine(text: "Location is only on while the app is open. Set it to Always, or arriving does nothing with the app closed.") }
            }
            if !places.isEmpty {
                Section {
                    Map(initialPosition: .automatic, interactionModes: []) {
                        ForEach(places) { p in
                            MapCircle(center: p.center, radius: p.radius)
                                .foregroundStyle(Color(hex: colour(p.modeID)).opacity(0.35))
                                .stroke(Color(hex: colour(p.modeID)), lineWidth: 2)
                            Annotation(p.name, coordinate: p.center) {
                                RoughCircle().fill(Color(hex: colour(p.modeID))).frame(width: 14, height: 14)
                                    .overlay(RoughCircle().stroke(.white, lineWidth: 3))
                            }
                        }
                    }
                    .frame(height: 170)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    ForEach($places) { $p in row($p) }
                        .onDelete { places.remove(atOffsets: $0); save() }
                }
            }
            Section {
                Button(finding ? "Finding you…" : "Add where I am now") { Task { await addHere() } }
                    .disabled(finding)
                    .foregroundStyle(Color.ink)
            } footer: {
                Text(failed ? "Couldn't find where you are. Check Location is on for Dot Points in Settings."
                     : "Needs Location set to Always, so it works when the app is closed. Your location stays on your phone.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Places")
        // Back from an answer, or from Settings.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in status = Places.shared.status }
        .alert("Name this place", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Gym, Office, Home…", text: $newName)
            Button("Add") { add() }
            Button("Cancel", role: .cancel) { naming = nil }
        }
    }

    private func row(_ p: Binding<Place>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "mappin.circle.fill").foregroundStyle(Palette.dot(colour(p.wrappedValue.modeID)))
                TextField("Name", text: p.name).font(.headline).onSubmit(save)
                Spacer()
                Menu {
                    ForEach(modes) { m in Button(m.name) { p.wrappedValue.modeID = m.id; save() } }
                } label: {
                    HStack(spacing: 6) {
                        RoughCircle().fill(Palette.dot(colour(p.wrappedValue.modeID))).frame(width: 10, height: 10)
                        Text(modes.first { $0.id == p.wrappedValue.modeID }?.name ?? "Mode").fontWeight(.semibold)
                    }
                    .foregroundStyle(Color.ink)
                }
            }
            HStack {
                Menu {
                    ForEach(Place.When.allCases) { w in Button(w.label) { p.wrappedValue.when = w; save() } }
                } label: { Text(p.wrappedValue.when.label).font(.subheadline) }
                Text("·").foregroundStyle(Color.mute)
                Menu {
                    ForEach([100.0, 150, 250, 500], id: \.self) { r in Button("Within \(Int(r)) m") { p.wrappedValue.radius = r; save() } }
                } label: { Text("Within \(Int(p.wrappedValue.radius)) m").font(.subheadline) }
            }
            .tint(Color.mute)
        }
        .padding(.vertical, 4)
    }

    private func colour(_ id: UUID) -> String { modes.first { $0.id == id }?.colorHex ?? "#4A4744" }

    private func addHere() async {
        finding = true
        defer { finding = false }
        guard let loc = await Places.shared.here() else { failed = true; return }
        failed = false
        newName = ""
        naming = loc
    }

    private func add() {
        guard let loc = naming else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        let mode = modes.first { $0.id == Clock.activeModeID } ?? modes.first
        guard let mode else { return }
        places.append(Place(name: name.isEmpty ? "Place \(places.count + 1)" : name,
                            lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, modeID: mode.id))
        naming = nil
        save()
        Places.shared.askAlways()
        Task { await Nudges.requestPermission() }
    }

    private func save() { Places.shared.list = places }
}
