import Foundation

// MARK: - URL Token Helpers
//
// Pure helpers for inserting a `?token=…` query item onto a URL without disturbing the
// path or other query parameters. Lives here, not on `URL` itself, so the rewrite rule
// has one home and the test surface stays headless (AGENTS.md §3).
//
// The OpenClaw gateway requires `?token=…` on every navigation; this is the function
// the navigation delegate uses to add it. See https://github.com/Vuhuydiet/DynamicIsland/issues/2
// for the design.

public enum WebAppURLToken {

    /// The query parameter name the OpenClaw gateway expects.
    ///
    /// Exposed so tests and the navigation delegate share the same string.
    public static let queryName = "token"

    /// Whether `url` already carries `?token=…` (or `&token=…`) in its query.
    ///
    /// The check is value-agnostic: an empty value still counts as "present," because
    /// the gateway's own behaviour when `token=` is empty is "reject," and rewriting
    /// on top of an explicit empty token would mask that rejection from the user.
    public static func hasToken(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        guard let items = components.queryItems else { return false }
        return items.contains { $0.name == queryName }
    }

    /// Returns `url` with `?token=<value>` (or `&token=<value>`) appended, or `nil`
    /// when the URL has no scheme.
    ///
    /// Existing query items stay in place; the token is added at the end so a copy of
    /// the result into a browser looks like the URL `openclaw dashboard` itself prints.
    /// Returns `nil` only when `URLComponents` cannot rebuild the URL, which is rare
    /// and surfaces a malformed input rather than being silently swallowed.
    public static func appending(token: String, to url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = components.queryItems ?? []
        // Replace any existing token rather than appending a second one.
        items.removeAll { $0.name == queryName }
        items.append(URLQueryItem(name: queryName, value: token))
        components.queryItems = items
        return components.url
    }
}
