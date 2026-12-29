import Foundation
import CloudKit
import CoreData
import SwiftUI

/// What iCloud last said about the backup, so the Modes page can tell you the truth about it.
@MainActor
@Observable
final class CloudStatus {
    static let shared = CloudStatus()

    private(set) var last: Date?
    private(set) var problem: String?
    /// The problem was sending, not fetching.
    private var sending = Store.defaults.object(forKey: "cloud.sending") as? Bool ?? true

    private init() {
        let t = Store.defaults.double(forKey: "cloud.last")
        last = t > 0 ? Date(timeIntervalSince1970: t) : nil
        problem = Store.defaults.string(forKey: "cloud.problem")
    }

    /// Listen from launch: the first backup can happen before the Modes page is ever opened.
    func start() {
        NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main) { note in
            guard let e = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event,
                  let end = e.endDate else { return }
            let export = e.type == .export, ok = e.succeeded
            let trouble = ok ? nil : Self.words(for: e.error, export: export)
            Task { @MainActor in CloudStatus.shared.heard(export: export, ok: ok, trouble: trouble, at: end) }
        }
    }

    private func heard(export: Bool, ok: Bool, trouble: String?, at: Date) {
        if export && ok {
            last = at
            problem = nil
        } else if ok && !sending {
            // Fetching works again.
            problem = nil
        } else if let trouble, export || problem == nil {
            problem = trouble
            sending = export
        }
        Store.defaults.set(sending, forKey: "cloud.sending")
        Store.defaults.set(last?.timeIntervalSince1970 ?? 0, forKey: "cloud.last")
        Store.defaults.set(problem, forKey: "cloud.problem")
    }

    /// Nil for the passing kind (no signal, iCloud busy), which sorts itself out.
    nonisolated static func words(for error: Error?, export: Bool = true) -> String? {
        guard let error else { return nil }
        var codes: [CKError.Code] = []
        if let ck = error as? CKError {
            codes = [ck.code] + (ck.partialErrorsByItemID ?? [:]).values.compactMap { ($0 as? CKError)?.code }
        }
        if codes.contains(.quotaExceeded) { return "Your iCloud storage is full, so new changes aren't backed up." }
        if codes.contains(.notAuthenticated) { return "iCloud isn't signed in, so new changes aren't backed up." }
        let passing: Set<CKError.Code> = [.networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .accountTemporarilyUnavailable]
        if codes.contains(where: passing.contains) { return nil }
        return export ? "The last backup didn't go through. It will try again by itself."
            : "Changes from iCloud didn't come through. It will try again by itself."
    }

    var signedIn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    var label: String {
        if !signedIn { return "Sign in to iCloud to back up" }
        if !Store.syncs { return "iCloud backup isn't running" }
        if problem != nil { return "iCloud backup needs a look" }
        guard let last else { return "Backs up with your next change" }
        if Date.now.timeIntervalSince(last) < 60 { return "Backed up just now" }
        return "Backed up \(last.formatted(.relative(presentation: .named)))"
    }

    var symbol: String {
        if !signedIn || !Store.syncs { return "icloud.slash" }
        if problem != nil { return "exclamationmark.icloud" }
        return last == nil ? "icloud" : "checkmark.icloud"
    }
}
