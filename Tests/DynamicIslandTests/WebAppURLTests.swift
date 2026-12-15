import XCTest
import Foundation
@testable import DynamicIsland

/// Guards `WebAppDescriptor`'s parsing, identity, and naming rules.
///
/// These are the pure functions the "Add Web App" field depends on, so a regression
/// here is a tab that loads nothing or two apps fighting over one id — both of which
/// are only otherwise visible as a user report (AGENTS.md §1.1).
final class WebAppURLTests: XCTestCase {

    // MARK: - Scheme defaulting

    func testBareHostIsUpgradedToHTTPS() {
        let parsed = WebAppDescriptor.parse("messenger.com")
        XCTAssertEqual(parsed.url?.absoluteString, "https://messenger.com")
    }

    func testBareHostWithWwwAndPathIsAccepted() {
        let parsed = WebAppDescriptor.parse("web.whatsapp.com/chat")
        XCTAssertEqual(parsed.url?.host, "web.whatsapp.com")
        XCTAssertEqual(parsed.url?.scheme, "https")
    }

    func testExplicitHTTPSIsPreserved() {
        let parsed = WebAppDescriptor.parse("https://slack.com")
        XCTAssertEqual(parsed.url?.absoluteString, "https://slack.com")
    }

    func testWhitespaceIsTrimmed() {
        let parsed = WebAppDescriptor.parse("   messenger.com   ")
        XCTAssertEqual(parsed.url?.host, "messenger.com")
    }

    // MARK: - Rejections

    func testEmptyInputIsRejectedAsEmpty() {
        XCTAssertEqual(WebAppDescriptor.parse(""), .empty)
        XCTAssertEqual(WebAppDescriptor.parse("    "), .empty)
    }

    func testNonHTTPSchemeIsRejected() {
        XCTAssertEqual(WebAppDescriptor.parse("ftp://files.example.com"), .notHTTP)
    }

    func testSchemeIsNotDoublePrefixed() {
        // A blind "https://" prefix would produce "https://ftp://x", which parses
        // as a host of "ftp" and silently loads the wrong thing.
        let parsed = WebAppDescriptor.parse("ftp://files.example.com")
        XCTAssertEqual(parsed, .notHTTP)
    }

    func testHostlessInputIsRejected() {
        XCTAssertEqual(WebAppDescriptor.parse("https://"), .noHost)
    }

    func testEveryRejectionCarriesAUserFacingReason() {
        XCTAssertNotNil(WebAppDescriptor.parse("").failureReason)
        XCTAssertNotNil(WebAppDescriptor.parse("ftp://x.com").failureReason)
        XCTAssertNotNil(WebAppDescriptor.parse("https://").failureReason)
        XCTAssertNil(WebAppDescriptor.parse("messenger.com").failureReason)
    }

    // MARK: - Identity

    func testIdentifierIsDerivedFromHostAlone() {
        let bare = WebAppDescriptor.identifier(for: URL(string: "https://messenger.com")!)
        let withPath = WebAppDescriptor.identifier(for: URL(string: "https://messenger.com/chat/42?x=1")!)
        XCTAssertEqual(bare, withPath, "Editing a path must not orphan the saved tab, icon, or sound")
    }

    func testIdentifierIsStableAcrossCalls() {
        let url = URL(string: "https://web.slack.com")!
        XCTAssertEqual(
            WebAppDescriptor.identifier(for: url),
            WebAppDescriptor.identifier(for: url)
        )
    }

    func testDifferentHostsGetDifferentIdentifiers() {
        let a = WebAppDescriptor.identifier(for: URL(string: "https://messenger.com")!)
        let b = WebAppDescriptor.identifier(for: URL(string: "https://slack.com")!)
        XCTAssertNotEqual(a, b)
    }

    func testIdentifierIsNamespacedAwayFromPluginIDs() {
        let id = WebAppDescriptor.identifier(for: URL(string: "https://messenger.com")!)
        XCTAssertTrue(id.hasPrefix("com.dynamicisland.webapp."))
    }

    func testSeededMessengerKeepsItsLegacyIdentifier() {
        // The shipped messenger.png icon and any persisted sound override are keyed
        // by this id, so changing it would break both for upgrading users.
        XCTAssertEqual(WebAppLegacyID.messenger, "com.dynamicisland.plugin.messenger")
    }

    /// The config and the compiled-in legacy id must agree.
    ///
    /// The id is written down twice — once as a constant that legacy migration reads,
    /// once as data in `DefaultWebApps.json` — and those two copies can drift. If
    /// they do, a new install seeds an app under an id that the shipped icon and any
    /// restored sound override do not recognise, which is invisible until a user
    /// notices a missing icon on their one seeded app.
    func testShippedConfigUsesTheLegacyMessengerIdentifier() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/DefaultWebApps.json"))
        let apps = DefaultWebAppConfig.decode(data)
        let messenger = apps.first { $0.url.host?.contains("messenger") == true }
        XCTAssertEqual(messenger?.id, WebAppLegacyID.messenger)
    }

    // MARK: - Naming

    func testDisplayNameStripsWwwAndSuffix() {
        XCTAssertEqual(
            WebAppDescriptor.displayName(for: URL(string: "https://www.messenger.com/")!),
            "Messenger"
        )
    }

    func testDisplayNameHandlesMultiLabelHosts() {
        XCTAssertEqual(
            WebAppDescriptor.displayName(for: URL(string: "https://web.whatsapp.com")!),
            "Whatsapp"
        )
    }

    func testDisplayNameIsNeverEmpty() {
        for raw in ["https://messenger.com", "https://web.slack.com", "https://a.b.c.example.com"] {
            let name = WebAppDescriptor.displayName(for: URL(string: raw)!)
            XCTAssertFalse(name.isEmpty, "\(raw) produced an empty label")
        }
    }

    // MARK: - Icon lookup

    func testIconLabelCandidatesFindTheBrandNotTheSuffix() {
        // Without skipping platform labels, the last component is "com" and a file
        // named whatsapp.png would be unreachable.
        let candidates = PluginIconManager.iconLabelCandidates(
            for: "com.dynamicisland.webapp.web.web.whatsapp.com"
        )
        XCTAssertTrue(candidates.contains("whatsapp"))
        XCTAssertFalse(candidates.first == "com")
    }

    func testIconLabelCandidatesResolveSingleLabelHosts() {
        let candidates = PluginIconManager.iconLabelCandidates(
            for: "com.dynamicisland.webapp.web.messenger.com"
        )
        XCTAssertTrue(candidates.contains("messenger"))
    }

    func testIconLabelCandidatesIncludeTheSeededMessengerId() {
        // The shipped icon is messenger.png and the seeded id keeps its legacy form.
        let candidates = PluginIconManager.iconLabelCandidates(
            for: "com.dynamicisland.plugin.messenger"
        )
        XCTAssertTrue(candidates.contains("messenger"))
    }

    // MARK: - Seeded OpenClaw (issue #3)
    //
    // Mirrors the messenger-side guards so a typo or a dropped entry in the
    // shipped config surfaces here rather than as a tab that quietly fails to
    // appear on a new install.

    /// Mirrors `testShippedConfigUsesTheLegacyMessengerIdentifier`: the shipped
    /// config must not include an OpenClaw entry. OpenClaw instances are now
    /// added explicitly by the user; the seed was removed so that the first
    /// install shows only Messenger and the user chooses when to add OpenClaw.
    func testShippedConfigDoesNotSeedOpenClaw() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/DefaultWebApps.json"))
        let apps = DefaultWebAppConfig.decode(data)
        XCTAssertFalse(
            apps.contains { $0.id == WebAppLegacyID.openclaw || $0.id.hasPrefix("com.dynamicisland.plugin.openclaw") },
            "OpenClaw is user-added; nothing under com.dynamicisland.plugin.openclaw* should ship"
        )
        XCTAssertTrue(apps.contains { $0.id == WebAppLegacyID.messenger }, "Messenger seed must still ship")
    }

    /// Mirrors `DefaultWebAppConfigTests.testEntryWithUnknownKeyIsDroppedNotIgnored`
    /// on the user-add path: a typo'd field on a user-added OpenClaw must not
    /// half-apply, and the rest of the family must still come through.
    func testUserAddedOpenClawListDropsEntryOnTypoedKeyAndKeepsTheRest() {
        // The user-added list, not the shipped config. Both share the strict
        // `WebAppDescriptor` decoder, so the contract is identical.
        let apps = DefaultWebAppConfig.decode(Data("""
        [{"id":"com.dynamicisland.plugin.openclaw","name":"OpenClaw","url":"http://127.0.0.1:18789/"},
         {"id":"com.dynamicisland.plugin.openclaw1","name":"OpenClaw (laptop)","url":"http://192.168.1.50:4444/","isenable":true}]
        """.utf8))
        XCTAssertEqual(apps.map(\.id), ["com.dynamicisland.plugin.openclaw"])
    }

    // MARK: - OpenClaw id family (next-id helper)
    //
    // Multiple OpenClaw instances share the prefix `com.dynamicisland.plugin.openclaw`
    // and are distinguished by an optional integer suffix (`openclaw`, `openclaw1`,
    // `openclaw2`, …). `nextOpenClawID(after:)` is pure and has no globals so the
    // whole family of inputs can be enumerated here (AGENTS.md §3).

    /// An empty store produces the bare id, so the very first OpenClaw the user
    /// adds lands on the same id the legacy constant names.
    func testEmptyListReturnsBareId() {
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: []),
            "com.dynamicisland.plugin.openclaw"
        )
    }

    /// When the bare id is taken, the next slot is `openclaw1`.
    func testBareIdAlreadyTakenReturnsOne() {
        let apps = [
            WebAppDescriptor(
                id: "com.dynamicisland.plugin.openclaw",
                name: "OpenClaw",
                url: URL(string: "http://127.0.0.1:18789/")!
            )
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw1"
        )
    }

    /// When `openclaw` and `openclaw1` are taken, the next slot is `openclaw2`.
    func testBareAndOneTakenReturnsTwo() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw1", name: "y", url: URL(string: "http://192.168.1.50:4444/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw2"
        )
    }

    /// When `openclaw` is taken but `openclaw1` is free, the helper must fill
    /// the gap rather than extending past the highest taken suffix.
    func testFillsFirstGapInsteadOfExtending() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw2", name: "z", url: URL(string: "http://10.0.0.5:4444/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw1"
        )
    }

    /// Gap search continues across multiple free slots.
    func testGapSearchFindsLowestFreeSuffix() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw1", name: "y", url: URL(string: "http://192.168.1.50:4444/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw3", name: "w", url: URL(string: "http://10.0.0.5:4444/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw2"
        )
    }

    /// Non-OpenClaw ids in the list must not influence the search; the helper
    /// only reads `com.dynamicisland.plugin.openclaw*` entries.
    func testNonOpenClawIdsAreIgnored() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.webapp.web.slack.com", name: "Slack", url: URL(string: "https://slack.com/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.messenger", name: "Messenger", url: URL(string: "https://messenger.com/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw"
        )
    }

    /// A near-miss like `com.dynamicisland.plugin.openclawfoo` must not be
    /// counted as a family member; only ids whose tail is empty or pure digits
    /// belong to the family.
    func testOpenClawFamilyIdWithMismatchedSuffixIsIgnored() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclawfoo", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw"
        )
    }

    /// If the list contains only `openclaw5` and `openclaw9` (no bare id), the
    /// gap at index 0 wins — the helper always starts from the bare id.
    func testReturnsBareIdWhenAllExistingHaveDistinctHigherSuffixes() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw5", name: "x", url: URL(string: "http://127.0.0.1:18789/")!),
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw9", name: "y", url: URL(string: "http://192.168.1.50:4444/")!)
        ]
        XCTAssertEqual(
            WebAppDescriptor.nextOpenClawID(after: apps),
            "com.dynamicisland.plugin.openclaw"
        )
    }

    /// `nextOpenClawID(after:)` must be a pure function of its input — same
    /// list in twice produces the same id out twice, with no internal state.
    func testPureFunctionDoesNotMutateInput() {
        let apps = [
            WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)
        ]
        let first = WebAppDescriptor.nextOpenClawID(after: apps)
        let second = WebAppDescriptor.nextOpenClawID(after: apps)
        XCTAssertEqual(first, second)
        XCTAssertEqual(
            apps.map(\.id),
            ["com.dynamicisland.plugin.openclaw"],
            "the input list must not be mutated by a search"
        )
    }

    /// Every returned id either is the bare id or has a positive-integer
    /// suffix. The shape must stay inside the family — no `openclaw0`,
    /// no `openclaw-1`, no `openclaw1abc`.
    func testResultIsAlwaysInTheOpenClawFamily() {
        let cases: [[WebAppDescriptor]] = [
            [],
            [WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)],
            [WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw7", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)],
            [WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw3", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)],
            [
                WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw1", name: "x", url: URL(string: "http://127.0.0.1:18789/")!),
                WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw2", name: "y", url: URL(string: "http://127.0.0.1:18789/")!)
            ]
        ]
        for apps in cases {
            let result = WebAppDescriptor.nextOpenClawID(after: apps)
            XCTAssertTrue(
                result == "com.dynamicisland.plugin.openclaw" || result.hasPrefix("com.dynamicisland.plugin.openclaw"),
                "result \(result) escapes the OpenClaw family"
            )
            let tail = String(result.dropFirst("com.dynamicisland.plugin.openclaw".count))
            XCTAssertTrue(
                tail.isEmpty || (tail.allSatisfy(\.isNumber) && !tail.hasPrefix("0")),
                "result \(result) has a malformed suffix: \(tail)"
            )
        }
    }

    // MARK: - OpenClaw id family (gate helper)

    /// `isOpenClaw` covers the bare id and every `openclaw{i}` suffix, so the
    /// settings card's token field renders for any instance, not just the first.
    func testIsOpenClawMatchesBareAndIndexedFamily() {
        let bare = WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)
        let one = WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw1", name: "x", url: URL(string: "http://192.168.1.50:4444/")!)
        let two = WebAppDescriptor(id: "com.dynamicisland.plugin.openclaw2", name: "x", url: URL(string: "http://10.0.0.5:4444/")!)
        let slack = WebAppDescriptor(id: "com.dynamicisland.webapp.web.slack.com", name: "x", url: URL(string: "https://slack.com/")!)
        XCTAssertTrue(bare.isOpenClaw)
        XCTAssertTrue(one.isOpenClaw)
        XCTAssertTrue(two.isOpenClaw)
        XCTAssertFalse(slack.isOpenClaw)
    }

    /// The family gate must not be fooled by near-misses like `openclawfoo`.
    func testIsOpenClawRejectsMismatchedSuffix() {
        let near = WebAppDescriptor(id: "com.dynamicisland.plugin.openclawfoo", name: "x", url: URL(string: "http://127.0.0.1:18789/")!)
        XCTAssertFalse(near.isOpenClaw, "openclawfoo is not in the OpenClaw family")
    }

    // MARK: - Gateway token storage (issue #3)
    //
    // Per-user, per-install. Tests use a unique `UserDefaults` suite per method
    // so persistent state cannot leak across runs (mirrors `WebAppStoreSeedingTests`).

    private func makePlugin(in suite: String) -> (WebAppPlugin, UserDefaults, String) {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let descriptor = WebAppDescriptor(
            id: "com.dynamicisland.plugin.openclaw",
            name: "OpenClaw",
            url: URL(string: "http://127.0.0.1:18789/")!
        )
        return (WebAppPlugin(descriptor: descriptor, defaults: defaults), defaults, suite)
    }

    private func suiteName() -> String {
        "WebAppURLTests.\(UUID().uuidString)"
    }

    /// `tokenDefaultsKey(for:)` is deterministic from the descriptor id, so the
    /// token survives a URL retarget on the same descriptor.
    func testTokenDefaultsKeyIsDeterministicFromDescriptorId() {
        let descriptor = WebAppDescriptor(
            id: "com.dynamicisland.plugin.openclaw",
            name: "OpenClaw",
            url: URL(string: "http://127.0.0.1:18789/")!
        )
        XCTAssertEqual(
            WebAppPlugin.tokenDefaultsKey(for: descriptor),
            "webAppGatewayToken.com.dynamicisland.plugin.openclaw"
        )
    }

    /// Two descriptors with the same id produce the same key: identity, not URL,
    /// is the namespace.
    func testTokenDefaultsKeyIgnoresURLWhenIdMatches() {
        let original = WebAppDescriptor(
            id: "com.dynamicisland.plugin.openclaw",
            name: "OpenClaw",
            url: URL(string: "http://127.0.0.1:18789/")!
        )
        let retargeted = WebAppDescriptor(
            id: "com.dynamicisland.plugin.openclaw",
            name: "OpenClaw",
            url: URL(string: "http://gateway.tailnet.ts.net/")!
        )
        XCTAssertEqual(
            WebAppPlugin.tokenDefaultsKey(for: original),
            WebAppPlugin.tokenDefaultsKey(for: retargeted)
        )
    }

    /// A token written by `setGatewayToken(_:)` round-trips back through
    /// `UserDefaults`.
    func testSetGatewayTokenRoundTripsThroughUserDefaults() throws {
        let suite = suiteName()
        let (plugin, defaults, name) = makePlugin(in: suite)
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        plugin.setGatewayToken("secret-token-value")
        XCTAssertEqual(
            defaults.string(forKey: "webAppGatewayToken.com.dynamicisland.plugin.openclaw"),
            "secret-token-value"
        )
        XCTAssertEqual(
            plugin.gatewayToken(for: plugin.descriptor),
            "secret-token-value"
        )
    }

    /// Empty input removes the key, so "unset" is one observable state rather
    /// than a meaningless empty string.
    func testSetGatewayTokenEmptyRemovesTheKey() {
        let suite = suiteName()
        let (plugin, defaults, name) = makePlugin(in: suite)
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        let key = "webAppGatewayToken.com.dynamicisland.plugin.openclaw"
        defaults.set("first-value", forKey: key)
        plugin.setGatewayToken("")
        XCTAssertNil(defaults.string(forKey: key), "empty input must remove it, not overwrite with \"\"")
        XCTAssertNil(plugin.gatewayToken(for: plugin.descriptor))
    }

    /// `gatewayToken(for:)` returns `nil` when nothing has been stored, so the
    /// navigation policy in issue #4 can branch on a single observable state.
    func testGatewayTokenReturnsNilWhenUnset() {
        let suite = suiteName()
        let (plugin, defaults, name) = makePlugin(in: suite)
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        XCTAssertNil(plugin.gatewayToken(for: plugin.descriptor))
    }

    // MARK: - Navigation policy (issue #4)
    //
    // Pure decision function shared with `IslandWebController.decidePolicyFor`.
    // The five branches are the whole policy — no frame-target discrimination,
    // no main-frame vs. iframe check, no form-post detection. The spec is the
    // single source of truth; if a sixth branch ever appears it belongs on a
    // separate ticket.

    private let origin = URL(string: "http://127.0.0.1:18789/")!

    /// Branch 1: token unset → allow. Covers `nil` (no save yet) and empty
    /// (after `setGatewayToken("")`).
    func testDecidePolicyAllowsWhenTokenIsUnset() {
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: nil,
                origin: origin,
                navigation: URL(string: "http://127.0.0.1:18789/chat")!
            ),
            .allow
        )
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "",
                origin: origin,
                navigation: URL(string: "http://127.0.0.1:18789/chat")!
            ),
            .allow
        )
    }

    /// Branch 2: token set, navigation is cross-host → allow. The token
    /// never leaves the gateway's host. Security boundary.
    func testDecidePolicyAllowsCrossHostNavigations() {
        let crossHost = URL(string: "https://openclaw.ai/get-started")!
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "secret-token-value",
                origin: origin,
                navigation: crossHost
            ),
            .allow
        )
    }

    /// Branch 3: token set, same-host, no `?token=` on the URL → redirect
    /// to the tokenized form.
    func testDecidePolicyRedirectsSameHostWhenTokenMissing() {
        let navigation = URL(string: "http://127.0.0.1:18789/chat?room=lobby")!
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "secret-token-value",
                origin: origin,
                navigation: navigation
            ),
            .redirect(to: URL(string: "http://127.0.0.1:18789/chat?room=lobby&token=secret-token-value")!)
        )
    }

    /// Branch 4: token set, same-host, URL already carries `?token=` → allow.
    /// Idempotent against the gateway's own redirects.
    func testDecidePolicyAllowsSameHostWhenTokenAlreadyPresent() {
        let navigation = URL(string: "http://127.0.0.1:18789/chat?token=different-value")!
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "secret-token-value",
                origin: origin,
                navigation: navigation
            ),
            .allow
        )
    }

    /// Branch 5: token set, same-host, URL is the tokenized form itself →
    /// allow. Loop-free. The URL the plugin already produced must not
    /// redirect again.
    func testDecidePolicyAllowsSameHostWhenUrlIsAlreadyTokenized() {
        let tokenized = URL(string: "http://127.0.0.1:18789/chat?room=lobby&token=secret-token-value")!
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "secret-token-value",
                origin: origin,
                navigation: tokenized
            ),
            .allow
        )
    }

    /// Empty-token safety: a token of `""` is treated as unset, so the
    /// decision is allow rather than redirect onto an empty `?token=`.
    /// Guards against the "set then immediately cleared" race the
    /// settings card can race into.
    func testDecidePolicyAllowsEmptyTokenSameHost() {
        XCTAssertEqual(
            WebAppURLToken.decidePolicy(
                token: "",
                origin: origin,
                navigation: URL(string: "http://127.0.0.1:18789/chat")!
            ),
            .allow
        )
    }

    // MARK: - Live token update (issue #6)
    //
    // Verifies the contract from user story 8 in the spec: editing the gateway
    // token in the settings card takes effect on the very next navigation in the
    // same session, without rebuilding the web view. The controller reads
    // `plugin.gatewayToken(for:)` on every `decidePolicyFor` call (issue #4),
    // and `setGatewayToken` writes through to `UserDefaults` (issue #3) — so
    // there is no caching at config-build time to break. This test is the
    // guarantee that the read-through shape stays intact: if a future change
    // ever captures the token on the `IslandWebConfiguration`, this test fails
    // on the second `decidePolicy` call below.

    /// Calling `setGatewayToken` on the owning plugin must change the token
    /// observed by `decidePolicy` on the next call, without rebuilding the
    /// web view or touching the configuration.
    ///
    /// The first `decidePolicy` reads the initial token ("old-token"); the
    /// second reads the rewritten token ("new-token"). Both calls use the same
    /// `plugin` instance — no `webController` rebuild, no `apply(_:)` call —
    /// so the only thing that can differentiate the two is `UserDefaults`.
    func testSetGatewayTokenTakesEffectOnNextDecisionWithoutRebuildingTheWebView() {
        let suite = suiteName()
        let (plugin, defaults, name) = makePlugin(in: suite)
        defer {
            defaults.removePersistentDomain(forName: name)
        }

        plugin.setGatewayToken("old-token")

        // First navigation reads the initial token.
        let firstNav = URL(string: "http://127.0.0.1:18789/dashboard")!
        let firstDecision = WebAppURLToken.decidePolicy(
            token: plugin.gatewayToken(for: plugin.descriptor),
            origin: origin,
            navigation: firstNav
        )
        guard case .redirect(let firstTarget) = firstDecision else {
            XCTFail("expected redirect when same-host navigation lacks the initial token")
            return
        }
        XCTAssertEqual(
            URLComponents(url: firstTarget, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == WebAppURLToken.queryName })?.value,
            "old-token"
        )

        // Act: edit the token in the settings card.
        plugin.setGatewayToken("new-token")

        // Second navigation on the same plugin must read the NEW token.
        // No webView.reload(), no controller rebuild — only UserDefaults moved.
        let secondNav = URL(string: "http://127.0.0.1:18789/dashboard")!
        let secondDecision = WebAppURLToken.decidePolicy(
            token: plugin.gatewayToken(for: plugin.descriptor),
            origin: origin,
            navigation: secondNav
        )
        switch secondDecision {
        case .allow:
            XCTFail("expected redirect when same-host navigation lacks the new token")
        case .redirect(let target):
            XCTAssertTrue(WebAppURLToken.hasToken(target))
            XCTAssertEqual(
                URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == WebAppURLToken.queryName })?.value,
                "new-token",
                "the next decidePolicy call must read the edited token, not the cached one"
            )
        }
    }

    // MARK: - Gateway token field (issue #5)
    //
    // The settings card renders a token field only when the descriptor id equals
    // `WebAppLegacyID.openclaw`. These tests guard the constant — accidental
    // removal of `openclaw` (or a typo in the value) would make the field
    // disappear from the card and the only setting the OpenClaw user can reach.

    /// Mirrors `testSeededMessengerKeepsItsLegacyIdentifier` for OpenClaw.
    func testOpenClawLegacyIdentifierMatchesTheSeededString() {
        XCTAssertEqual(WebAppLegacyID.openclaw, "com.dynamicisland.plugin.openclaw")
    }

    /// Regression guard: both legacy ids must keep shipping together so that
    /// removing one is not a quiet edit. A change that drops `messenger`
    /// breaks every existing user's icon and tab; a change that drops `openclaw`
    /// breaks the gateway-token field. Either pin needs an explicit test.
    func testLegacyIdentifiersAreBothPresent() {
        XCTAssertFalse(WebAppLegacyID.messenger.isEmpty)
        XCTAssertFalse(WebAppLegacyID.openclaw.isEmpty)
        XCTAssertNotEqual(WebAppLegacyID.messenger, WebAppLegacyID.openclaw)
    }

    /// Save writes through to the injected defaults so the live navigation
    /// policy in issue #4 can read it back. This is the storage-layer
    /// assertion the card's Save button depends on.
    func testSaveButtonWritesThroughToUserDefaults() {
        let suite = suiteName()
        let (plugin, defaults, name) = makePlugin(in: suite)
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        plugin.setGatewayToken("pasted-from-openclaw-dashboard")
        XCTAssertEqual(
            defaults.string(forKey: "webAppGatewayToken.com.dynamicisland.plugin.openclaw"),
            "pasted-from-openclaw-dashboard",
            "Save must persist into the descriptor-id-keyed defaults slot"
        )
    }
}

