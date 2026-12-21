import Foundation
import Security

/// The small Supabase backend that lets Grok read a summary and send suggestions.
/// Plain URLSession against Supabase's REST and auth endpoints; no SDK.
enum Backend {
    // Filled in once the Supabase project exists. Both are safe to ship in the app.
    static let url = URL(string: "https://YOUR-PROJECT.supabase.co")!
    static let anonKey = ""

    static var isConfigured: Bool { !anonKey.isEmpty && !url.absoluteString.contains("YOUR-PROJECT") }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Session (anonymous sign-in, no account screen)

    private struct AuthReply: Decodable {
        let access_token: String
        let refresh_token: String
        let expires_in: Double
    }

    private static var accessToken: String? {
        get { Keychain.get("sb.access") }
        set { Keychain.set("sb.access", newValue) }
    }
    private static var refreshToken: String? {
        get { Keychain.get("sb.refresh") }
        set { Keychain.set("sb.refresh", newValue) }
    }
    private static var expiresAt: Date {
        get { Date(timeIntervalSince1970: Store.defaults.double(forKey: "sb.expires")) }
        set { Store.defaults.set(newValue.timeIntervalSince1970, forKey: "sb.expires") }
    }

    /// A valid access token, signing in or refreshing as needed.
    static func token() async throws -> String {
        if let t = accessToken, expiresAt > .now.addingTimeInterval(60) { return t }
        if let r = refreshToken, let reply = try? await auth("token", query: "grant_type=refresh_token", body: ["refresh_token": r]) {
            store(reply); return reply.access_token
        }
        // No session, or the refresh token is gone: sign in anonymously again.
        // (A new anonymous user means old keys stop working; that only happens if the keychain is wiped.)
        let reply = try await auth("signup", query: nil, body: [:])
        store(reply)
        return reply.access_token
    }

    private static func store(_ r: AuthReply) {
        accessToken = r.access_token
        refreshToken = r.refresh_token
        expiresAt = .now.addingTimeInterval(r.expires_in)
    }

    private static func auth(_ path: String, query: String?, body: [String: String]) async throws -> AuthReply {
        var req = URLRequest(url: URL(string: url.absoluteString + "/auth/v1/" + path + (query.map { "?" + $0 } ?? ""))!)
        req.httpMethod = "POST"
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(data, resp)
        return try JSONDecoder().decode(AuthReply.self, from: data)
    }

    // MARK: Calls

    /// POST /rest/v1/rpc/<name> as the signed-in phone.
    @discardableResult
    static func rpc(_ name: String, _ args: [String: Any]) async throws -> Data {
        try await rest("rpc/" + name, method: "POST", body: args)
    }

    /// GET /rest/v1/<table>?<query> as the signed-in phone.
    static func select(_ table: String, query: String) async throws -> Data {
        try await rest(table + "?" + query, method: "GET", body: nil)
    }

    private static func rest(_ path: String, method: String, body: [String: Any]?) async throws -> Data {
        guard isConfigured else { throw Failure(message: "The Grok link isn't set up yet.") }
        let t = try await token()
        var req = URLRequest(url: URL(string: url.absoluteString + "/rest/v1/" + path)!)
        req.httpMethod = method
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(data, resp)
        return data
    }

    private static func check(_ data: Data, _ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let msg = (obj?["message"] ?? obj?["msg"] ?? obj?["error_description"]) as? String
        throw Failure(message: msg ?? "The server said \(http.statusCode).")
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

/// Tiny keychain wrapper for the session tokens.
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
