import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Thingiverse's sign-in for apps that can't keep a secret. It hands the app a token that works like a key, for this person only.
/// See https://www.thingiverse.com/developers/getting-started
public struct ThingiverseSignIn: Sendable {
    /// The app's public name at Thingiverse. Not a secret.
    let client: String
    /// Where Thingiverse sends the person afterwards. Has to be the address in the app's registration.
    let callback: String
    /// Comes back with the answer, so an answer to another request isn't taken for this one.
    let mark: String

    public init(client: String, callback: String, mark: String = UUID().uuidString) {
        self.client = client
        self.callback = callback
        self.mark = mark
    }

    /// Where the person signs in and allows the app.
    public var page: URL {
        var parts = URLComponents(string: "https://www.thingiverse.com/login/oauth/authorize")!
        parts.queryItems = [URLQueryItem(name: "client_id", value: client), URLQueryItem(name: "redirect_uri", value: callback), URLQueryItem(name: "response_type", value: "token"), URLQueryItem(name: "state", value: mark)]
        return parts.url!
    }

    public enum Problem: Error, Equatable { case refused, unreadable }

    /// The token in the address Thingiverse sent the person to. It stands behind the "#".
    public func token(in answer: URL) throws -> String {
        var found: [String: String] = [:]
        let parts = URLComponents(url: answer, resolvingAgainstBaseURL: false)
        for text in [parts?.percentEncodedQuery, parts?.percentEncodedFragment].compactMap({ $0 }) {
            var form = URLComponents()
            form.percentEncodedQuery = text
            for item in form.queryItems ?? [] { found[item.name] = item.value }
        }
        guard found["error"] == nil else { throw Problem.refused }
        guard let token = found["access_token"], !token.isEmpty, found["state"] ?? mark == mark else { throw Problem.unreadable }
        return token
    }

    /// Asks Thingiverse what a token is for.
    public func question(about token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://www.thingiverse.com/login/oauth/tokeninfo")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("access_token=\(Thingiverse.escaped(token))".utf8)
        return request
    }

    /// Whether Thingiverse says the token was made for this app. A token for another app must not be used.
    public func isOurs(_ answer: Data) -> Bool {
        guard let facts = try? JSONSerialization.jsonObject(with: answer) as? [String: Any], let owner = facts["audience"] ?? facts["aud"] else { return false }
        return "\(owner)" == client
    }
}
