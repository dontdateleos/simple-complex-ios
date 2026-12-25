import Foundation
import Security

/// The small Supabase backend that lets Grok read a summary and send suggestions.
/// Plain URLSession calls to its functions; no SDK and no sign-in.
enum Backend {
    // Shares Print Run's Supabase project; everything Dot Points uses there is named sc_.
    // The publishable key is meant to ship in apps.
    static let url = URL(string: "https://caaxycmobhssxclrakim.supabase.co")!
    static let anonKey = "sb_publishable_zvZhatlvUg6F_CDzTmxX9A_Vlv0n3PX"

    static var isConfigured: Bool { !anonKey.isEmpty }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// This phone's private code: "scd_" plus 64 hex characters, made once and kept in the keychain.
    /// The server keeps only its hash and makes the device's row the first time it sees it.
    static var device: String {
        if let d = Keychain.get("sc.device") { return d }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let d = "scd_" + bytes.map { String(format: "%02x", $0) }.joined()
        Keychain.set("sc.device", d)
        return d
    }

    /// Whether this phone has ever used the link. Checking never makes a code.
    static var hasDevice: Bool { Keychain.get("sc.device") != nil }

    /// After the server has deleted everything under the code: drop it, so the next key starts a new one.
    static func forgetDevice() { Keychain.set("sc.device", nil) }

    /// POST /rest/v1/rpc/<name>, with this phone's device code added as p_device.
    @discardableResult
    static func rpc(_ name: String, _ args: [String: Any] = [:]) async throws -> Data {
        guard isConfigured else { throw Failure(message: "The Grok link isn't set up yet.") }
        var body = args
        body["p_device"] = device
        var req = URLRequest(url: URL(string: url.absoluteString + "/rest/v1/rpc/" + name)!)
        req.httpMethod = "POST"
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw Failure(message: (obj?["message"] as? String) ?? "The server said \(http.statusCode).")
        }
        return data
    }

    /// Supabase timestamps, with or without fractional seconds.
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// Tiny keychain wrapper for the device code.
enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.jordandf.simplecomplex.backend",
         kSecAttrAccount as String: key]
    }

    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ key: String, _ value: String?) {
        SecItemDelete(query(key) as CFDictionary)
        guard let value else { return }
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}
