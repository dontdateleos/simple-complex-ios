// Off until Apple approves Family Controls for this app: without that approval no signed build can carry the
// entitlement, and every upload would be turned away. The Build workflow compiles this with QUIET_APPS so it stays sound.
// Once approved: add `com.apple.developer.family-controls: true` to the app's entitlements in project.yml, and
// QUIET_APPS to its SWIFT_ACTIVE_COMPILATION_CONDITIONS.
#if QUIET_APPS
import SwiftUI
import FamilyControls
import ManagedSettings

/// Apps you've picked to go quiet while a mode's clock runs. The picks hold only on this phone, as Apple's
/// tokens for apps mean nothing on another.
@MainActor
enum QuietApps {
    private static let store = ManagedSettingsStore()
    private static func key(_ mode: UUID) -> String { "quiet.\(mode.uuidString)" }

    static func picks(_ mode: UUID) -> FamilyActivitySelection {
        Store.defaults.data(forKey: key(mode)).flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) } ?? FamilyActivitySelection()
    }

    static func save(_ picks: FamilyActivitySelection, for mode: UUID) {
        Store.defaults.set(try? JSONEncoder().encode(picks), forKey: key(mode))
        apply()
    }

    /// Match the shields to the clock: up while a mode with picks runs, down otherwise.
    static func apply() {
        guard AuthorizationCenter.shared.authorizationStatus == .approved else { return }
        let p = Clock.isRunning ? Clock.activeModeID.map(picks) : nil
        store.shield.applications = p.flatMap { $0.applicationTokens.isEmpty ? nil : $0.applicationTokens }
        store.shield.webDomains = p.flatMap { $0.webDomainTokens.isEmpty ? nil : $0.webDomainTokens }
        store.shield.applicationCategories = p.flatMap { $0.categoryTokens.isEmpty ? nil : .specific($0.categoryTokens) }
    }
}

/// In Modes: which apps go quiet in this one.
struct QuietAppsRow: View {
    let mode: UUID
    @State private var picks = FamilyActivitySelection()
    @State private var picking = false
    @State private var refused = false

    private var count: Int { picks.applicationTokens.count + picks.categoryTokens.count + picks.webDomainTokens.count }

    var body: some View {
        Button { Task { await open() } } label: {
            HStack {
                Text("Quiet some apps").foregroundStyle(Color.ink)
                Spacer()
                Text(count == 0 ? "None" : "\(count)").foregroundStyle(Color.mute)
            }
        }
        .onAppear { picks = QuietApps.picks(mode) }
        .familyActivityPicker(isPresented: $picking, selection: $picks)
        .onChange(of: picks) { _, v in QuietApps.save(v, for: mode) }
        .alert("Screen Time access is off", isPresented: $refused) {} message: {
            Text("To quiet apps, allow Dot Points in Settings → Screen Time.")
        }
    }

    private func open() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            picking = true
        } catch { refused = true }
    }
}
#endif
