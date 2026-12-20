import AppKit
import Combine
import SwiftUI

@MainActor
final class OrcaChatStore: ObservableObject {
    static let shared = OrcaChatStore()

    private static let orderKey = "orcaProjectOrder"
    @Published private var projectOrder = OrcaProjectOrder(
        saved: UserDefaults.standard.stringArray(forKey: OrcaChatStore.orderKey) ?? []
    )
    @Published private(set) var collapsedProjects = Set<String>()
    @Published private(set) var chats: [OrcaChat] = []
    @Published private(set) var selection: String?
    @Published private(set) var truncated = false
    @Published private(set) var problem: String?
    @Published private(set) var loading = true
    @Published private(set) var refreshing = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var history: OrcaHistory?
    @Published private(set) var readFailed = false
    @Published private(set) var drafts: [String: String] = [:]
    @Published private(set) var deliveries: [String: ComposeState] = [:]
    private var forms: [String: OrcaAnswerForm] = [:]
    @Published var showSidebar = true
    @Published var browsing = false
    @Published var alerts = !UserDefaults.standard.bool(forKey: "orcaAlertsMuted") {
        didSet {
            UserDefaults.standard.set(!alerts, forKey: "orcaAlertsMuted")
            monitors.removeAll()
            refresh()
        }
    }

    enum ComposeState { case sending, accepted, queued, unconfirmed }
    enum Surface: Hashable { case island, side }
    private var surfaces = Set<Surface>()
    @Published private(set) var unavailable: [String] = []
    private var monitors: [String: OrcaActivityMonitor] = [:]
    private var snapshots: [String: OrcaList] = [:]
    private var offline = Set<String>()
    private var environments: [OrcaEnvironment] = [.local]
    private var discovery: Task<Void, Never>?
    private var discoveryFailed = false
    private enum ReloadStep: Hashable { case hosts, list(String), transcript }
    private var pendingReload = Set<ReloadStep>()
    private var subscriptions = Set<AnyCancellable>()
    private var polls: [String: Task<Void, Never>] = [:]
    private var reading: Task<Void, Never>?
    private var client: OrcaClient?
    private var runningPID: pid_t?
    private var lastRead: OrcaChat?
    private var screensAsleep = false

    var selectedChat: OrcaChat? { chats.first { $0.id == selection } }

    func projects(matching query: String) -> [OrcaProject] {
        let matches = query.isEmpty ? chats : chats.filter { chat in
            [chat.name, chat.project, chat.machine, chat.agentName, chat.workspace ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return projectOrder.groups(for: matches)
    }

    func toggleProject(_ name: String) {
        if !collapsedProjects.insert(name).inserted { collapsedProjects.remove(name) }
    }

    func reorderProjects(_ names: [String]) {
        var next = projectOrder
        next.reorder(names)
        saveOrder(next)
    }

    private func saveOrder(_ next: OrcaProjectOrder) {
        guard next.names != projectOrder.names else { return }
        projectOrder = next
        UserDefaults.standard.set(next.names, forKey: Self.orderKey)
    }

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.publisher(for: event)
                .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
                .filter { $0.bundleIdentifier == OrcaClient.bundleID }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &subscriptions)
        }
        // Catch work started directly in Orca as the user switches back to a movie.
        workspace.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0.bundleIdentifier == OrcaClient.bundleID }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, surfaces.isEmpty, !busy else { return }
                refresh()
            }
            .store(in: &subscriptions)
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.publisher(for: event)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] notification in
                    self?.screensAsleep = notification.name == NSWorkspace.screensDidSleepNotification
                    self?.refresh()
                }
                .store(in: &subscriptions)
        }
        SettingsManager.shared.$hiddenTabs
            .combineLatest(PluginManager.shared.$activePlugins)
            .map { hidden, active in
                !hidden.contains(OrcaPlugin.identifier) && active.contains { $0.id == OrcaPlugin.identifier }
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
    }

    func present(_ surface: Surface, visible: Bool) {
        let wasClosed = surfaces.isEmpty
        if visible {
            surfaces.insert(surface)
        } else {
            surfaces.remove(surface)
        }
        guard wasClosed != surfaces.isEmpty else { return }
        if surfaces.isEmpty { releaseTranscript() }
        if !surfaces.isEmpty || !monitoring { refresh() }
    }

    private func releaseTranscript() {
        reading?.cancel()
        lastRead = nil
        if history != nil { history = nil }
        finishReloadStep(.transcript)
    }

    func select(_ id: String) {
        browsing = false
        guard selection != id else { return }
        selection = id
        history = nil
        readFailed = false
        lastRead = nil
        readSelection()
    }

    func openNotification(_ id: String) {
        select(id)
        if let chat = selectedChat { collapsedProjects.remove(chat.project) }
        if !surfaces.isEmpty { refresh() }
    }

    private var monitoring: Bool {
        alerts && SettingsManager.shared.isTabVisible(OrcaPlugin.tab)
            && PluginManager.shared.isPluginEnabled(id: OrcaPlugin.identifier)
    }

    private var busy: Bool { chats.contains { $0.status == .working } }

    // The CLI starts a process per query. Reserve frequent checks for active
    // turns and let the system coalesce background wakeups.
    private func refreshInterval(for id: String) -> Duration {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if snapshots[id]?.chats.contains(where: { $0.status == .working }) == true {
            return .seconds(lowPower ? 12 : 6)
        }
        if surfaces.isEmpty || offline.contains(id) { return .seconds(lowPower ? 120 : 60) }
        return .seconds(lowPower ? 30 : 15)
    }

    private func stopPolling() {
        polls.values.forEach { $0.cancel() }
        polls.removeAll()
        discovery?.cancel()
        discovery = nil
        pendingReload.removeAll()
        if refreshing { refreshing = false }
        if lastChecked != nil { lastChecked = nil }
    }

    func refreshMachines() {
        guard !refreshing else { return }
        discovery?.cancel()
        discovery = nil
        refresh(manual: true)
    }

    private func finishReloadStep(_ step: ReloadStep) {
        guard pendingReload.remove(step) != nil, pendingReload.isEmpty else { return }
        lastChecked = Date()
        refreshing = false
    }

    func refresh(manual: Bool = false) {
        guard !screensAsleep else {
            stopPolling()
            releaseTranscript()
            return
        }
        guard monitoring || !surfaces.isEmpty else {
            stopPolling()
            monitors.removeAll()
            return
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: OrcaClient.bundleID)
            .first { !$0.isTerminated }
        if runningPID != running?.processIdentifier {
            stopPolling()
            forms.removeAll()
            monitors.removeAll()
            snapshots.removeAll()
            offline.removeAll()
            environments = [.local]
            discoveryFailed = false
            unavailable = []
            runningPID = running?.processIdentifier
            releaseTranscript()
            chats = []
        }
        guard let bundle = running?.bundleURL else {
            client = nil
            problem = "Open Orca to connect to your chats."
            loading = false
            return
        }
        let cli = OrcaClient(executable: bundle.appendingPathComponent("Contents/Resources/bin/orca"))
        client = cli
        if manual {
            refreshing = true
            pendingReload = [.hosts]
        }
        for environment in environments { poll(environment, using: cli) }
        guard discovery == nil else { return }
        // Host discovery can involve network I/O. It must never gate the local list.
        discovery = Task {
            while !Task.isCancelled {
                do {
                    let remotes = try await cli.remoteEnvironments()
                    guard !Task.isCancelled else { return }
                    discoveryFailed = false
                    reconcile([.local] + remotes, using: cli)
                } catch {
                    guard !Task.isCancelled else { return }
                    discoveryFailed = true
                    publishChats()
                }
                finishReloadStep(.hosts)
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(30))
            }
        }
    }

    private func reconcile(_ next: [OrcaEnvironment], using cli: OrcaClient) {
        for old in environments where !next.contains(old) {
            polls.removeValue(forKey: old.id)?.cancel()
            finishReloadStep(.list(old.id))
            monitors[old.id] = nil
            snapshots[old.id] = nil
            offline.remove(old.id)
        }
        environments = next
        for environment in next where polls[environment.id] == nil {
            poll(environment, using: cli)
        }
        publishChats()
    }

    private func poll(_ environment: OrcaEnvironment, using cli: OrcaClient) {
        let id = environment.id
        polls[id]?.cancel()
        if refreshing { pendingReload.insert(.list(id)) }
        polls[id] = Task {
            while !Task.isCancelled {
                do {
                    let list = try await cli.list(environment)
                    guard !Task.isCancelled else { return }
                    offline.remove(id)
                    snapshots[id] = list
                    if monitoring { notifyChanges(in: list, on: environment) }
                } catch {
                    guard !Task.isCancelled else { return }
                    offline.insert(id)
                    snapshots[id] = nil
                }
                publishChats(freshList: id)
                finishReloadStep(.list(id))
                let interval = refreshInterval(for: id)
                try? await Task.sleep(for: interval, tolerance: interval / 10)
            }
        }
    }

    private func notifyChanges(in list: OrcaList, on environment: OrcaEnvironment) {
        for (chat, activity) in monitors[environment.id, default: OrcaActivityMonitor()].update(list) {
            let title = activity == .finished ? "Orca · Turn finished" : "Orca · Input needed"
            PluginNotificationManager.shared.post(
                pluginId: OrcaPlugin.identifier,
                title: title, body: "\(chat.machine) · \(chat.agentName) · \(chat.project)",
                soundEnabled: false,
                item: .init(id: chat.id, compactLabel: activity.label, symbol: activity.symbol,
                            tint: activity == .finished ? .mint : .orange)
            )
        }
    }

    private func publishChats(freshList: String? = nil) {
        let missing = environments.filter { offline.contains($0.id) }.map(\.name)
            + (discoveryFailed ? ["Host discovery"] : [])
        if unavailable != missing { unavailable = missing }
        guard !snapshots.isEmpty || offline.count == environments.count else { return }
        let failure = snapshots.isEmpty ? "Couldn’t reach Orca on any machine." : nil
        if problem != failure { problem = failure }
        if loading { loading = false }
        let partial = snapshots.values.contains { $0.truncated }
        if truncated != partial { truncated = partial }
        let sorted = snapshots.values.flatMap(\.chats).sorted {
            if $0.updatedAt == $1.updatedAt { return $0.id < $1.id }
            return ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0)
        }
        if chats != sorted {
            var next = projectOrder
            next.include(Set(sorted.map(\.project)))
            saveOrder(next)
            chats = sorted
        }
        // Never switch the composer to another session if a chat disappears.
        if !surfaces.isEmpty, selection == nil, let first = chats.first {
            select(first.id)
            return
        }
        guard let chat = selectedChat else {
            releaseTranscript()
            return
        }
        // Host discovery and other machines also publish snapshots. Force a read
        // only when the selected machine's requested list has actually returned.
        let machine = chat.environment.id
        readSelection(force: freshList == machine && pendingReload.contains(.list(machine)))
    }

    func readSelection(force: Bool = false) {
        guard !screensAsleep, !surfaces.isEmpty, let client, let chat = selectedChat,
              force || chat != lastRead else { return }
        reading?.cancel()
        lastRead = chat
        readFailed = false
        if refreshing { pendingReload.insert(.transcript) }
        reading = Task {
            do {
                let latest = try await client.read(chat)
                guard !Task.isCancelled, selection == chat.id else { return }
                if let prompt = latest.prompt {
                    if forms[chat.id]?.prompt != prompt { forms[chat.id] = OrcaAnswerForm(prompt) }
                } else if !latest.needsAnswer && !chat.status.needsInput {
                    forms[chat.id] = nil
                }
                if history != latest { history = latest }
            } catch {
                guard !Task.isCancelled else { return }
                lastRead = nil
                readFailed = true
            }
            finishReloadStep(.transcript)
        }
    }

    func image(at path: String, chatID: String) async throws -> Data {
        guard let client, !surfaces.isEmpty, !screensAsleep,
              let chat = selectedChat, chat.id == chatID else { throw CancellationError() }
        return try await client.image(at: path, in: chat)
    }

    func form(for chat: OrcaChat) -> OrcaAnswerForm? {
        guard selection == chat.id, let form = forms[chat.id], form.prompt == history?.prompt else { return nil }
        return form
    }

    func answer(_ form: OrcaAnswerForm, in chat: OrcaChat) {
        guard let client, let current = selectedChat, current.id == chat.id, !readFailed,
              self.form(for: current) === form, form.prompt.matches(current),
              let reply = form.beginSending() else { return }
        Task {
            let status = await client.answer(reply, in: current)
            form.finish(status)
            guard forms[current.id] === form else { return }
            if selection == current.id { lastRead = nil }
            if polls[current.environment.id] != nil { poll(current.environment, using: client) }
        }
    }

    func edit(_ text: String, in id: String) {
        drafts[id] = text
        if deliveries[id] != .sending { deliveries[id] = nil }
    }

    func canSend(_ chat: OrcaChat) -> Bool {
        selection == chat.id && !chat.status.needsInput && client != nil && problem == nil && !readFailed &&
        history?.orcaSessionId == chat.orcaSessionId && history?.needsAnswer == false &&
        deliveries[chat.id] != .sending &&
        (drafts[chat.id]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    func send(in chat: OrcaChat) {
        guard let client, let current = selectedChat, current.id == chat.id,
              canSend(current), let text = drafts[chat.id] else { return }
        deliveries[chat.id] = .sending
        Task {
            do {
                let result = try await client.send(text, to: current)
                if drafts[chat.id] == text { drafts[chat.id] = nil }
                deliveries[chat.id] = result == .queued ? .queued : .accepted
                if selection == chat.id { lastRead = nil }
                if polls[current.environment.id] != nil { poll(current.environment, using: client) }
            } catch {
                // An interrupted command may already have reached Orca. Never replay it automatically.
                deliveries[chat.id] = .unconfirmed
            }
        }
    }
}
