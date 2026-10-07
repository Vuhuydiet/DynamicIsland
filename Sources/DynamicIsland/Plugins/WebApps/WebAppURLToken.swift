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

    // MARK: - Navigation policy
    //
    // The decision function used by `WKNavigationDelegate.decidePolicyFor`. Lives
    // here, not on the controller, so the rewrite rule is one pure function
    // exercised headlessly by tests (AGENTS.md §3). See
    // https://github.com/Vuhuydiet/DynamicIsland/issues/4 for the five branches.

    /// What the navigation delegate should do with a pending navigation.
    ///
    /// `.allow` lets the navigation proceed unmodified. `.redirect(to:)` cancels the
    /// pending navigation and asks the caller to `load` the target URL in its place
    /// — the cancel-and-redirect shape that hides the rewrite from the URL display
    /// so the address bar shows the tokenized URL, indistinguishable from the one
    /// `openclaw dashboard` itself prints.
    public enum Decision: Equatable {
        case allow
        case redirect(to: URL)
    }

    /// Decides whether a navigation should proceed, be redirected to a tokenized
    /// URL, or be allowed across host boundaries.
    ///
    /// The five branches:
    /// 1. `token == nil` or empty → `.allow` (no rewrite possible or wanted).
    /// 2. Cross-host (`navigation.host != origin.host`) → `.allow`. The token
    ///    never leaves the gateway's host — security boundary, hard-coded.
    /// 3. Same-host, no `?token=` already on `navigation` → `.redirect(to:)`
    ///    using `appending(token:to:)`. If the URL components cannot be rebuilt,
    ///    fall back to `.allow` so the page still loads rather than refusing.
    /// 4. Same-host, `navigation` already carries `?token=` → `.allow`
    ///    (idempotent against the gateway's own redirects; the loop-free
    ///    "already-tokenized" case is a no-op rewrite that would otherwise loop).
    public static func decidePolicy(
        token: String?,
        origin: URL,
        navigation: URL
    ) -> Decision {
        guard let token, !token.isEmpty else { return .allow }
        guard navigation.host == origin.host else { return .allow }
        if hasToken(navigation) { return .allow }
        guard let target = appending(token: token, to: navigation) else { return .allow }
        return .redirect(to: target)
    }
}
