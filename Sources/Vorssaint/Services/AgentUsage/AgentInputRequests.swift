// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import Foundation

/// A Claude Code session waiting for its person: it asked a question, needs
/// a permission or ended its turn on a question in the app's next-step box. Claude Code's session logs cannot tell this apart from work
/// going on, so a hook Claude Code runs on those moments drops one small file
/// per waiting call in `AgentInputSupport.folder` and removes it when the call
/// finishes, the person answers or the turn ends. A session waits while any of
/// its files is there.
struct AgentInputRequest: Equatable, Identifiable {
    enum Reason: String, Equatable {
        /// `choice` is a question in the Claude app's next-step box.
        case question, permission, choice
    }

    /// Claude's session id, which is also its log's file name.
    let session: String
    let reason: Reason
    let tool: String?
    /// The folder the session works in, for its name.
    let cwd: String
    let since: Date
    /// The app the session runs in, brought forward from the notice.
    let app: String?

    var id: String { session }
    var project: String { (cwd as NSString).lastPathComponent }
}

enum AgentInputSupport {
    /// Next to Claude Code's own files, where its hook can write without
    /// knowing which Vorssaint build reads it.
    /// In the Claude profile AI agents follows, so each profile's hook and
    /// waits stay its own.
    static func folder(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       profile: ClaudeAccountProfile = .selected()) -> URL {
        ClaudeHookSetup.vorssaintFolder(home: home, profile: profile)
            .appending(path: "needs-input", directoryHint: .isDirectory)
    }

    /// Where the hook notes the app each session runs in: one small file per
    /// session, named after it, holding that app's bundle id. Beside the
    /// waits, not among them, so nothing here ever counts as a wait.
    static func appsFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                           profile: ClaudeAccountProfile = .selected()) -> URL {
        ClaudeHookSetup.vorssaintFolder(home: home, profile: profile)
            .appending(path: "apps", directoryHint: .isDirectory)
    }

    /// A note older than this belongs to a session long gone.
    static let hostAppKeptFor: TimeInterval = 7 * 24 * 3600

    /// The app a session runs in, as its hook saw it at the last prompt:
    /// Stacki, a terminal, the Claude app. Nil when it never said.
    static func hostApp(forSession session: String, folder: URL = appsFolder(), now: Date = Date()) -> String? {
        guard isSessionID(session) else { return nil }
        for name in Set([session, session.lowercased()]) {
            let url = folder.appending(path: name)
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(modified) < hostAppKeptFor,
                  let data = boundedContents(of: url, limit: 256),
                  let id = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  id.range(of: #"^[A-Za-z0-9.-]{1,155}$"#, options: .regularExpression) != nil else { continue }
            return id
        }
        return nil
    }

    /// Removes notes of sessions not seen for a week. Only the hook's own
    /// files in the folder itself: a session note or a leftover temp file,
    /// never a link, a folder or anything else found there.
    static func pruneHostApps(folder: URL = appsFolder(), now: Date = Date(),
                              fileManager: FileManager = .default) {
        // lstat on the plain path: a folder URL ends in "/", which follows a link.
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        for url in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [] {
            let name = url.lastPathComponent
            let tempSession = name.hasPrefix(".") ? name.dropFirst().split(separator: ".").first.map(String.init) : nil
            guard isSessionID(tempSession ?? name),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true, values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) >= hostAppKeptFor else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// A request left behind, as by a session that was killed mid-question,
    /// stops counting after this long.
    static let staleAfter: TimeInterval = 6 * 3600
    static let claudeAppBundleID = "com.anthropic.claudefordesktop"

    /// One file as the hook writes it: JSON with `session_id`, `reason`,
    /// `tool`, `cwd`, `app` and `since` (seconds since 1970). The file is
    /// named `<session>.<call>.json`, and the session in the name wins when
    /// the two disagree.
    static func parse(_ data: Data, fileName: String) -> AgentInputRequest? {
        guard let session = session(ofFile: fileName),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reason = (json["reason"] as? String).flatMap(AgentInputRequest.Reason.init(rawValue:)),
              let seconds = (json["since"] as? NSNumber)?.doubleValue, seconds.isFinite, seconds > 0 else { return nil }
        let tool = (json["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let app = (json["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return AgentInputRequest(session: session, reason: reason, tool: tool,
                                 cwd: json["cwd"] as? String ?? "",
                                 since: Date(timeIntervalSince1970: seconds), app: app)
    }

    /// Claude's ids are UUIDs; anything else in the folder is not a request
    /// and never becomes a path.
    static func isSessionID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil
    }

    /// Where the Claude app keeps a file per chat, which names the Claude
    /// Code session behind it.
    static func claudeChatsFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/Application Support/Claude/claude-code-sessions", directoryHint: .isDirectory)
    }

    /// The Claude app's id for the chat running a Claude Code session, as
    /// "local_…", or nil when no chat there runs it (as in a terminal).
    /// Archived chats are skipped. Chat files are read newest first, so a
    /// session that is working or waiting, whose chat the app has just
    /// written, is found after a file or two.
    static func claudeChat(forSession session: String, folder: URL = claudeChatsFolder(),
                           fileManager: FileManager = .default) -> String? {
        claudeChatEntry(forSession: session, folder: folder, fileManager: fileManager)?.id
    }

    /// The file the Claude app keeps for a session's chat.
    static func claudeChatFile(forSession session: String, folder: URL = claudeChatsFolder(),
                               fileManager: FileManager = .default) -> URL? {
        claudeChatEntry(forSession: session, folder: folder, fileManager: fileManager)?.file
    }

    /// The title the Claude app shows for a session's chat, as in its
    /// sidebar; nil when no chat there runs it or it has none yet.
    static func claudeChatTitle(forSession session: String, folder: URL = claudeChatsFolder(),
                                fileManager: FileManager = .default) -> String? {
        claudeChatEntry(forSession: session, folder: folder, fileManager: fileManager)?.title
    }

    /// A chat's title on one line, or nil when it has none.
    static func chatTitle(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(120))
    }

    /// Whether a chat's file is still there and not archived: the Claude app
    /// removes the file when the chat is deleted.
    static func chatIsOpen(_ file: URL) -> Bool {
        guard let data = boundedContents(of: file, limit: 32 << 20),
              let chat = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return chat["isArchived"] as? Bool != true
    }

    private static func claudeChatEntry(forSession session: String, folder: URL,
                                        fileManager: FileManager) -> (id: String, file: URL, title: String?)? {
        guard isSessionID(session) else { return nil }
        let wanted = session.lowercased()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        // Account, then workspace, then one file per chat.
        var files: [(url: URL, modified: Date)] = []
        for account in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            for workspace in (try? fileManager.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fileManager.contentsOfDirectory(at: workspace, includingPropertiesForKeys: Array(keys))) ?? []
                where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    files.append((file, (try? file.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast))
                }
            }
        }
        for file in files.sorted(by: { $0.modified > $1.modified }) {
            guard let data = boundedContents(of: file.url, limit: 32 << 20),
                  data.range(of: Data(wanted.utf8)) != nil || data.range(of: Data(session.uppercased().utf8)) != nil,
                  let chat = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = chat["sessionId"] as? String, isChatID(id),
                  chat["isArchived"] as? Bool != true else { continue }
            let runs = [chat["cliSessionId"], chat["lastAssistantCliSessionId"]]
                .compactMap { ($0 as? String)?.lowercased() }
            if runs.contains(wanted) { return (id, file.url, chatTitle(chat["title"])) }
        }
        return nil
    }

    /// Where a click on a session goes: its own chat in the Claude app, the
    /// chat used last when there is no session (the idle row), or else the
    /// app the session runs in.
    enum OpenTarget: Equatable {
        case chat(URL)
        case lastChat(URL)
        case app(String?)
    }

    static func openTarget(session: String?, app: String?, folder: URL = claudeChatsFolder()) -> OpenTarget {
        guard app == nil || app == claudeAppBundleID else { return .app(app) }
        guard let session else { return lastChatLink.map(OpenTarget.lastChat) ?? .app(app) }
        return claudeChat(forSession: session, folder: folder).flatMap(chatLink).map(OpenTarget.chat) ?? .app(app)
    }

    /// Claude app chats active since a moment, as finished sessions: the
    /// Claude Code session each runs, its folder's name and when it was last
    /// active. Only files written since then are read.
    static func recentClaudeChats(since: Date, folder: URL = claudeChatsFolder(),
                                  fileManager: FileManager = .default) -> [AgentRecentSessions.Finished] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        var found: [AgentRecentSessions.Finished] = []
        for account in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            for workspace in (try? fileManager.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fileManager.contentsOfDirectory(at: workspace, includingPropertiesForKeys: Array(keys))) ?? []
                where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    guard let modified = (try? file.resourceValues(forKeys: keys))?.contentModificationDate,
                          modified >= since,
                          let data = boundedContents(of: file, limit: 32 << 20),
                          let chat = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          chat["isArchived"] as? Bool != true,
                          let chatID = chat["sessionId"] as? String, isChatID(chatID),
                          let session = ((chat["lastAssistantCliSessionId"] ?? chat["cliSessionId"]) as? String)?.lowercased(),
                          isSessionID(session),
                          let active = (chat["lastActivityAt"] as? NSNumber)?.doubleValue else { continue }
                    let ended = Date(timeIntervalSince1970: active / 1000)
                    guard ended >= since else { continue }
                    let cwd = chat["cwd"] as? String ?? ""
                    found.append(.init(session: session, project: (cwd as NSString).lastPathComponent, ended: ended,
                                       chatFile: file, title: chatTitle(chat["title"])))
                }
            }
        }
        return found.sorted { $0.ended > $1.ended }
    }

    static func isChatID(_ text: String) -> Bool {
        text.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil
    }

    /// The Claude app's link that opens its most recently active chat.
    static let lastChatLink = URL(string: "claude://code/continue?session=last&source=desktop_action")

    /// The Claude app's link that opens one of its chats.
    static func chatLink(_ chat: String) -> URL? {
        guard isChatID(chat) else { return nil }
        return URL(string: "claude://code/continue?session=\(chat)&source=desktop_action")
    }

    /// The session a wait file belongs to, when its name is one the hook
    /// writes: a session id, then the call (a 32-digit hash, with `-2` to
    /// `-99` for another copy of an identical permission request, `notice` for a
    /// permission notification that names no call, or `choice` for a
    /// next-step question), then `.json`.
    static func session(ofFile name: String) -> String? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "json", isSessionID(String(parts[0])) else { return nil }
        let call = parts[1].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let hash = call[0]
        let isHash = hash.count == 32 && hash.allSatisfy { $0.isHexDigit }
        let copy = call.count == 2 ? Int(call[1]).flatMap { (2...99).contains($0) && String($0) == call[1] ? $0 : nil } : 1
        guard (isHash && copy != nil) || parts[1] == "notice" || parts[1] == "choice" else { return nil }
        return String(parts[0])
    }

    static func isStale(_ request: AgentInputRequest, now: Date) -> Bool {
        now.timeIntervalSince(request.since) > staleAfter
    }

    /// The session a live turn belongs to: its log's file name.
    static func sessionID(forLog path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The waiting sessions, oldest first, and the files of stale waits to
    /// remove. A session with several calls waiting shows its oldest, so a
    /// later call neither replaces it nor announces it again.
    static func read(folder: URL, now: Date,
                     fileManager: FileManager = .default) -> (requests: [AgentInputRequest], stale: [URL]) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        var oldest: [String: AgentInputRequest] = [:]
        var stale: [URL] = []
        for name in names.sorted() where session(ofFile: name) != nil {
            let url = folder.appending(path: name)
            guard let data = boundedContents(of: url), let request = parse(data, fileName: name) else { continue }
            if isStale(request, now: now) {
                stale.append(url)
            } else if let known = oldest[request.session], known.since <= request.since {
                continue
            } else {
                oldest[request.session] = request
            }
        }
        return (oldest.values.sorted { ($0.since, $0.session) < ($1.since, $1.session) }, stale)
    }

    /// The hook writes a few hundred bytes; anything bigger is not its file.
    static let maxFileSize = 8192

    /// A regular file's contents when it is small enough, checked on the
    /// file actually opened and bounded while reading, so a leftover never
    /// loads whole. Links are not followed, and a pipe or device swapped in
    /// is never read, so nothing can block the reads.
    static func boundedContents(of url: URL, limit: Int = maxFileSize) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    /// Removes a stale wait, checked again just before, so a fresh wait that
    /// took the same name since the folder was read stays.
    static func removeIfStale(_ url: URL, now: Date) {
        guard let data = boundedContents(of: url),
              let request = parse(data, fileName: url.lastPathComponent),
              isStale(request, now: now) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Requests that were not there before, for the notice.
    static func arrivals(_ requests: [AgentInputRequest], after previous: [AgentInputRequest]) -> [AgentInputRequest] {
        let known = Dictionary(previous.map { ($0.session, $0.since) }, uniquingKeysWith: { $1 })
        return requests.filter { known[$0.session] != $0.since }
    }
}

/// Watches the hook's folder while the AI section shows live activity and
/// publishes the sessions waiting for an answer.
final class AgentInputMonitor: ObservableObject {
    static let shared = AgentInputMonitor()

    @Published private(set) var requests: [AgentInputRequest] = []
    /// A session that has just started waiting.
    let arrived = PassthroughSubject<AgentInputRequest, Never>()

    private(set) var folder: URL
    /// The folder to watch now: the selected Claude profile's.
    private let currentFolder: () -> URL
    /// Brings the profile's hook script up to date, off the main thread.
    private let refreshHook: () -> Void
    private var profileObserver: NSObjectProtocol?
    private var source: DispatchSourceFileSystemObject?
    private var sweep: Timer?
    private var pendingReload: DispatchWorkItem?
    /// Folder reads happen here, never on the main thread.
    private let queue = DispatchQueue(label: "com.vorssaint.agent-input", qos: .utility)
    /// Bumped whenever watching stops or moves, so a read that finishes
    /// late never publishes the old folder's waits.
    private var generation = 0

    init(folder: @escaping () -> URL = { AgentInputSupport.folder() },
         refreshHook: @escaping () -> Void = { ClaudeHookSetup.refreshScript() }) {
        currentFolder = folder
        self.refreshHook = refreshHook
        self.folder = folder()
    }

    var isRunning: Bool { source != nil }

    /// Starts watching; harmless when already watching.
    func start() {
        guard source == nil else { return }
        folder = currentFolder()
        // Switching Claude profiles moves the hook's folder with it.
        if profileObserver == nil {
            profileObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.use(folder: self.currentFolder())
            }
        }
        watch()
    }

    private func watch() {
        // A hook set up by an older Vorssaint writes what this one reads.
        queue.async { [refreshHook] in refreshHook() }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Only a folder is watched; anything else in its place never blocks.
        let descriptor = open(folder.path, O_EVTONLY | O_NONBLOCK | O_DIRECTORY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .delete, .rename],
                                                               queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        // Stale requests age out with no file event to say so.
        let sweep = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.reload(announce: false) }
        sweep.tolerance = 10
        RunLoop.main.add(sweep, forMode: .common)
        self.sweep = sweep
        // What was already waiting at launch is the current state, not news.
        reload(announce: false)
    }

    func stop() {
        stopWatching()
        if let profileObserver { NotificationCenter.default.removeObserver(profileObserver) }
        profileObserver = nil
    }

    private func stopWatching() {
        generation += 1
        source?.cancel()
        source = nil
        sweep?.invalidate()
        sweep = nil
        pendingReload?.cancel()
        if !requests.isEmpty { requests = [] }
    }

    /// Watches another folder, as after switching Claude profiles: the old
    /// folder's waits go at once, and watching resumes only if it was on.
    func use(folder: URL) {
        guard folder.standardizedFileURL != self.folder.standardizedFileURL else { return }
        let wasRunning = isRunning
        stopWatching()
        self.folder = folder
        if wasRunning { watch() }
    }

    /// The hook writes a file in a few steps; one read after they settle.
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload(announce: true) }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func reload(announce: Bool) {
        let folder = folder
        let generation = generation
        queue.async { [weak self] in
            let (current, stale) = AgentInputSupport.read(folder: folder, now: Date())
            for url in stale { AgentInputSupport.removeIfStale(url, now: Date()) }
            self?.pruneHostAppsHourly(beside: folder)
            DispatchQueue.main.async {
                guard let self, self.generation == generation, self.isRunning else { return }
                let arrivals = announce ? AgentInputSupport.arrivals(current, after: self.requests) : []
                if current != self.requests { self.requests = current }
                for request in arrivals { self.arrived.send(request) }
            }
        }
    }

    /// Read and written on `queue` only.
    private var lastHostAppPrune = Date.distantPast

    private func pruneHostAppsHourly(beside folder: URL) {
        guard Date().timeIntervalSince(lastHostAppPrune) >= 3600 else { return }
        lastHostAppPrune = Date()
        AgentInputSupport.pruneHostApps(folder: folder.deletingLastPathComponent()
            .appending(path: "apps", directoryHint: .isDirectory))
    }

    /// Clears a session's next-step question, as when the person has seen
    /// it. The Claude app tells no hook when its box is dismissed, so this is
    /// the only way it goes before the next prompt. Questions and
    /// permissions are never dismissed: Claude is blocked on those.
    func dismissFollowUp(session: String) {
        guard AgentInputSupport.isSessionID(session) else { return }
        let file = folder.appending(path: "\(session).choice.json")
        queue.async { [weak self] in
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async { self?.reload(announce: false) }
        }
    }

    /// Brings forward the app the session runs in, the Claude app when the
    /// hook could not tell.
    static func bringForward(_ request: AgentInputRequest?) {
        bringForward(app: request?.app)
    }

    static func bringForward(app: String?) {
        let bundleID = app ?? AgentInputSupport.claudeAppBundleID
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// Opens the session's own chat when it runs in the Claude app, else
    /// brings forward the app it runs in. With no session, opens the chat
    /// used last. `openedChat` learns, on main, whether the session's own
    /// chat opened.
    static func openChat(session: String?, app: String?, openedChat: ((Bool) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            // A working or finished session has no wait to say where it runs;
            // its hook noted the app at the last prompt.
            let app = app ?? session.flatMap { AgentInputSupport.hostApp(forSession: $0) }
            let target = AgentInputSupport.openTarget(session: session, app: app)
            DispatchQueue.main.async {
                switch target {
                case .chat(let link):
                    let opened = NSWorkspace.shared.open(link)
                    if !opened { bringForward(app: app) }
                    openedChat?(opened)
                case .lastChat(let link):
                    if !NSWorkspace.shared.open(link) { bringForward(app: app) }
                    openedChat?(false)
                case .app(let app):
                    bringForward(app: app)
                    openedChat?(false)
                }
            }
        }
    }
}

/// Claude sessions that finished a moment ago, so the island's Now card can
/// keep them by name for a while and a click can still open their chat.
final class AgentRecentSessions: ObservableObject {
    struct Finished: Equatable {
        let session: String
        let project: String
        let ended: Date
        /// The Claude app's file for the session's chat; nil when it ran
        /// elsewhere, as in a terminal.
        var chatFile: URL? = nil
        /// The chat's title in the Claude app.
        var title: String? = nil
    }

    /// How long a finished session stays listed.
    static let window: TimeInterval = 15 * 60
    static let limit = 5

    @Published private(set) var finished: [Finished] = []
    /// The Claude app's chat titles of the sessions working, waiting or
    /// finished, by session, so the island names them as the app does.
    @Published private(set) var titles: [String: String] = [:]
    private var waitingSessions: Set<String> = []
    private var waitingSubscription: AnyCancellable?
    private var running: [String: AgentLiveSession] = [:]
    /// Sessions that finished, until their chat is found: one with none
    /// never shows, rather than showing for a moment.
    private var pending: [String: Finished] = [:]
    /// Rows a click found without a chat, kept out until working again.
    private var dismissed: Set<String> = []
    /// When a session's title was last looked for and not found, so a
    /// session with none is not looked for at every change.
    private var titleMisses: [String: Date] = [:]
    private var readingTitles = false
    /// Asked for while a read was going on: read new ones once it ends.
    private var titlesAgain = false
    private var subscription: AnyCancellable?
    private var sweep: Timer?

    /// With `chats`, sessions the Claude app ran recently are listed too,
    /// so one that finished before this started watching still shows.
    init(snapshots: AnyPublisher<AgentUsageSnapshot, Never>,
         chats: ((Date) -> [Finished])? = nil, chatFile: ((String) -> URL?)? = nil,
         chatIsOpen: @escaping (URL) -> Bool = AgentInputSupport.chatIsOpen,
         waiting: AnyPublisher<[String], Never>? = nil, title: ((String) -> String?)? = nil) {
        self.chats = chats
        self.chatFile = chatFile
        self.chatIsOpen = chatIsOpen
        self.titleLookup = title
        waitingSubscription = waiting?.receive(on: DispatchQueue.main).sink { [weak self] sessions in
            self?.waitingSessions = Set(sessions)
            self?.readTitles(onlyNew: true)
        }
        subscription = snapshots.receive(on: DispatchQueue.main).sink { [weak self] in self?.update(live: $0.live) }
        // Finished sessions age out, and the app's chats are read again,
        // even while nothing else changes.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.update(live: Array(self.running.values))
            self.readChats()
            self.dropClosedChats()
            // A new chat gets its title after its first turn.
            self.readTitles(onlyNew: false)
        }
        // Common modes, so it keeps time while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        sweep = timer
        readChats()
    }

    private let chats: ((Date) -> [Finished])?
    private let chatFile: ((String) -> URL?)?
    private let chatIsOpen: (URL) -> Bool
    private let titleLookup: ((String) -> String?)?

    /// Reads the titles of the sessions shown, or only of those not read
    /// yet, one read at a time. A session looked for in the last minute
    /// without a title waits for the next minute's read.
    func readTitles(onlyNew: Bool, now: Date = Date()) {
        guard let titleLookup else { return }
        guard !readingTitles else { titlesAgain = true; return }
        let shown = Set(running.keys).union(waitingSessions).union(finished.map(\.session))
        let sessions = onlyNew
            ? shown.filter { titles[$0] == nil && now.timeIntervalSince(titleMisses[$0] ?? .distantPast) >= 60 }
            : shown
        guard !sessions.isEmpty else { return }
        readingTitles = true
        DispatchQueue.global(qos: .utility).async {
            let found = sessions.map { ($0, titleLookup($0)) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingTitles = false
                var next = self.titles.filter { shown.contains($0.key) }
                for (session, title) in found {
                    // A read that finds nothing, as while the app rewrites
                    // the file, keeps the title already shown.
                    if let title { next[session] = title; self.titleMisses[session] = nil }
                    else { self.titleMisses[session] = now }
                }
                self.titleMisses = self.titleMisses.filter { shown.contains($0.key) }
                if next != self.titles { self.titles = next }
                if self.titlesAgain {
                    self.titlesAgain = false
                    self.readTitles(onlyNew: true)
                }
            }
        }
    }

    /// Removes a session, as when its chat turns out to be gone; it stays
    /// out until it works again.
    func forget(session: String) {
        dismissed.insert(session)
        finished.removeAll { $0.session == session }
    }

    /// Drops sessions whose chat was deleted or archived in the Claude app.
    func dropClosedChats() {
        let files = finished.compactMap { done in done.chatFile.map { (done.session, $0) } }
        guard !files.isEmpty else { return }
        let isOpen = chatIsOpen
        DispatchQueue.global(qos: .utility).async {
            let closed = files.filter { !isOpen($0.1) }.map(\.0)
            guard !closed.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in closed.forEach { self?.forget(session: $0) } }
        }
    }

    /// Finds the chat of sessions that just finished. One with no chat in
    /// the Claude app, deleted or never there (as in a terminal), has
    /// nothing a click could open, so it goes.
    private func findChats(for sessions: [String]) {
        guard let chatFile, !sessions.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let found = sessions.map { session in (session, chatFile(session)) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var ready: [Finished] = []
                for (session, file) in found {
                    guard var done = self.pending.removeValue(forKey: session), let file else { continue }
                    done.chatFile = file
                    ready.append(done)
                }
                self.add(ready)
            }
        }
    }

    private func readChats() {
        guard let chats else { return }
        let since = Date().addingTimeInterval(-Self.window)
        DispatchQueue.global(qos: .utility).async {
            let found = chats(since)
            DispatchQueue.main.async { [weak self] in self?.add(found) }
        }
    }

    /// Adds sessions known to have finished, unless working now or listed.
    func add(_ found: [Finished], now: Date = Date()) {
        var list = finished
        for done in found where running[done.session] == nil && !dismissed.contains(done.session)
            && !list.contains(where: { $0.session == done.session })
            && now.timeIntervalSince(done.ended) < Self.window {
            list.append(done)
        }
        list = Array(list.sorted { $0.ended > $1.ended }.prefix(Self.limit))
        if list != finished { finished = list }
        var named = titles
        for done in found { if let title = done.title, named[done.session] == nil { named[done.session] = title } }
        if named != titles { titles = named }
    }

    deinit { sweep?.invalidate() }

    /// Sessions that were working and no longer are move to the finished
    /// list, newest first; one working again leaves it.
    func update(live: [AgentLiveSession], now: Date = Date()) {
        let current = live.filter { $0.provider == .claude && !$0.id.contains("#") }
        var byID: [String: AgentLiveSession] = [:]
        for session in current {
            let id = AgentInputSupport.sessionID(forLog: session.id)
            if AgentInputSupport.isSessionID(id) { byID[id] = session }
        }
        var list = finished.filter { byID[$0.session] == nil && now.timeIntervalSince($0.ended) < Self.window }
        var ended: [String] = []
        for (id, session) in running where byID[id] == nil {
            list.removeAll { $0.session == id }
            let done = Finished(session: id, project: session.project, ended: now)
            // With chats to look in, it waits there until its chat is found.
            if chatFile == nil { list.insert(done, at: 0) } else { pending[id] = done }
            ended.append(id)
        }
        for id in byID.keys {
            dismissed.remove(id)
            pending[id] = nil
        }
        running = byID
        list = Array(list.prefix(Self.limit))
        if list != finished { finished = list }
        findChats(for: ended)
        readTitles(onlyNew: true)
    }
}
