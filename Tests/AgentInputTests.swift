// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

enum AgentInputContract {
    static func run(_ suite: TestSuite) {
        let session = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
        let since = 1_794_612_600.0
        let call = "0123456789abcdef0123456789abcdef"
        func file(_ json: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        }
        let question = file(["session_id": session, "reason": "question", "tool": "AskUserQuestion",
                             "cwd": "/Users/me/Projects/Vorssaint", "app": "com.anthropic.claudefordesktop",
                             "since": since])

        // Reading what the hook writes
        let parsed = AgentInputSupport.parse(question, fileName: "\(session).\(call).json")
        suite.expect(parsed?.session == session && parsed?.reason == .question
                        && parsed?.project == "Vorssaint" && parsed?.app == "com.anthropic.claudefordesktop"
                        && parsed?.since == Date(timeIntervalSince1970: since),
                     "a hook file becomes a waiting session with its reason, project, app and start")
        let permission = file(["reason": "permission", "tool": "Bash", "cwd": "", "app": "", "since": since])
        let permissionRequest = AgentInputSupport.parse(permission, fileName: "\(session).\(call).json")
        suite.expect(permissionRequest?.reason == .permission && permissionRequest?.app == nil
                        && permissionRequest?.project == "",
                     "a permission wait reads as one, and an empty app or folder is left out")
        suite.expect(AgentInputSupport.parse(question, fileName: "not-a-session.json") == nil
                        && AgentInputSupport.parse(question, fileName: "\(session).tmp") == nil
                        && AgentInputSupport.parse(Data("{".utf8), fileName: "\(session).\(call).json") == nil
                        && AgentInputSupport.parse(file(["reason": "lunch", "since": since]),
                                                   fileName: "\(session).\(call).json") == nil
                        && AgentInputSupport.parse(file(["reason": "question"]), fileName: "\(session).\(call).json") == nil,
                     "names that are not session ids, half-written files and unknown reasons are ignored")
        suite.expect(AgentInputSupport.session(ofFile: "\(session).\(call).json") == session
                        && AgentInputSupport.session(ofFile: "\(session).notice.json") == session
                        && AgentInputSupport.session(ofFile: "\(session).json") == nil
                        && AgentInputSupport.session(ofFile: "\(session).../x.json") == nil
                        && AgentInputSupport.session(ofFile: "\(session).ABC.json") == nil
                        && AgentInputSupport.session(ofFile: "\(session).\(call)-2.json") == session
                        && AgentInputSupport.session(ofFile: "\(session).\(call)-99.json") == session
                        && ["-1", "-100", "-02", "-x", "-"].allSatisfy {
                            AgentInputSupport.session(ofFile: "\(session).\(call)\($0).json") == nil
                        }
                        && AgentInputSupport.session(ofFile: ".\(session).\(call).tmp") == nil,
                     "a wait file is named after its session and one call")

        // Matching a live turn, ageing out and announcing
        suite.expect(AgentInputSupport.sessionID(forLog: "/Users/me/.claude/projects/x/\(session).jsonl") == session,
                     "a live turn is matched by its log's file name")
        let request = parsed!
        suite.expect(!AgentInputSupport.isStale(request, now: request.since.addingTimeInterval(3600))
                        && AgentInputSupport.isStale(request, now: request.since.addingTimeInterval(7 * 3600)),
                     "a wait left behind stops counting after six hours")
        let later = AgentInputRequest(session: session, reason: .permission, tool: "Bash", cwd: "",
                                      since: request.since.addingTimeInterval(90), app: nil)
        suite.expect(AgentInputSupport.arrivals([request], after: []) == [request]
                        && AgentInputSupport.arrivals([request], after: [request]).isEmpty
                        && AgentInputSupport.arrivals([later], after: [request]) == [later],
                     "only a new wait is announced, including a second one in the same session")

        // Reading a folder
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "vorssaint-agent-input-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = "11111111-2222-3333-4444-555555555555"
        try? question.write(to: folder.appending(path: "\(session).\(call).json"))
        try? file(["reason": "question", "since": since - 8 * 3600]).write(to: folder.appending(path: "\(old).\(call).json"))
        try? Data("{}".utf8).write(to: folder.appending(path: ".\(session).tmp"))
        let read = AgentInputSupport.read(folder: folder, now: Date(timeIntervalSince1970: since + 60))
        suite.expect(read.requests.map(\.session) == [session]
                        && read.stale.map(\.lastPathComponent) == ["\(old).\(call).json"],
                     "a folder read keeps current waits and hands back stale files to remove")
        let big = "22222222-3333-4444-5555-666666666666"
        let linked = "33333333-4444-5555-6666-777777777777"
        var oversized = question
        oversized.append(Data(repeating: 0x20, count: AgentInputSupport.maxFileSize))
        try? oversized.write(to: folder.appending(path: "\(big).\(call).json"))
        try? FileManager.default.createSymbolicLink(at: folder.appending(path: "\(linked).\(call).json"),
                                                    withDestinationURL: folder.appending(path: "\(session).\(call).json"))
        let guarded = AgentInputSupport.read(folder: folder, now: Date(timeIntervalSince1970: since + 60))
        suite.expect(guarded.requests.map(\.session) == [session]
                        && AgentInputSupport.boundedContents(of: folder.appending(path: "\(big).\(call).json")) == nil
                        && AgentInputSupport.boundedContents(of: folder.appending(path: "\(linked).\(call).json")) == nil,
                     "an oversized file or a link is never read as a wait")
        let pipe = folder.appending(path: "44444444-5555-6666-7777-888888888888.\(call).json")
        mkfifo(pipe.path, 0o600)
        let started = Date()
        let pipeRead = AgentInputSupport.boundedContents(of: pipe)
        suite.expect(pipeRead == nil && Date().timeIntervalSince(started) < 1,
                     "a pipe in the folder is never read and never blocks")
        try? FileManager.default.removeItem(at: pipe)

        // A stale wait whose name a fresh wait took since the read stays
        let reused = folder.appending(path: "\(old).\(call).json")
        try? file(["reason": "permission", "since": since - 8 * 3600]).write(to: reused)
        let staleNow = AgentInputSupport.read(folder: folder, now: Date(timeIntervalSince1970: since + 60)).stale
        try? file(["reason": "permission", "since": since + 30]).write(to: reused)
        AgentInputSupport.removeIfStale(reused, now: Date(timeIntervalSince1970: since + 60))
        let freshKept = FileManager.default.fileExists(atPath: reused.path)
        try? file(["reason": "permission", "since": since - 8 * 3600]).write(to: reused)
        AgentInputSupport.removeIfStale(reused, now: Date(timeIntervalSince1970: since + 60))
        suite.expect(staleNow.contains(reused) && freshKept && !FileManager.default.fileExists(atPath: reused.path),
                     "a stale wait is checked again before it goes, so a fresh one in its place stays")

        // A pipe where the folder should be never blocks watching
        let pipeFolder = folder.appending(path: "not-a-folder")
        mkfifo(pipeFolder.path, 0o600)
        let pipeMonitor = AgentInputMonitor(folder: { pipeFolder }, refreshHook: {})
        let watchStarted = Date()
        pipeMonitor.start()
        let watchTook = Date().timeIntervalSince(watchStarted)
        pipeMonitor.stop()
        try? FileManager.default.removeItem(at: pipeFolder)
        suite.expect(watchTook < 1 && !pipeMonitor.isRunning, "a pipe in place of the folder is never watched and never blocks")
        let otherCall = "fedcba9876543210fedcba9876543210"
        try? file(["reason": "permission", "tool": "Bash", "since": since + 30])
            .write(to: folder.appending(path: "\(session).\(otherCall).json"))
        try? file(["reason": "permission", "since": since + 40])
            .write(to: folder.appending(path: "\(session).notice.json"))
        let several = AgentInputSupport.read(folder: folder, now: Date(timeIntervalSince1970: since + 60)).requests
        suite.expect(several.count == 1 && several.first?.reason == .question
                        && several.first?.since == Date(timeIntervalSince1970: since),
                     "a session with several calls waiting reads as one wait, its oldest")
        try? FileManager.default.removeItem(at: folder.appending(path: "\(session).\(call).json"))
        let rest = AgentInputSupport.read(folder: folder, now: Date(timeIntervalSince1970: since + 60)).requests
        suite.expect(rest.count == 1 && rest.first?.reason == .permission,
                     "the session keeps waiting while another of its calls is left")
        try? FileManager.default.removeItem(at: folder.appending(path: "\(session).\(otherCall).json"))
        try? FileManager.default.removeItem(at: folder.appending(path: "\(session).notice.json"))

        // Watching follows the folder of the selected profile
        let otherFolder = folder.deletingLastPathComponent()
            .appending(path: "vorssaint-agent-input-other-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: otherFolder) }
        var watched = folder
        var refreshed = false
        let monitor = AgentInputMonitor(folder: { watched }, refreshHook: { refreshed = true })
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        let fresh = file(["session_id": session, "reason": "question", "since": Date().timeIntervalSince1970])
        try? fresh.write(to: folder.appending(path: "\(session).\(call).json"))
        monitor.start()
        settle()
        let beforeSwitch = monitor.requests.map(\.session)

        // Dismissing clears only a next-step question
        let choiceFile = folder.appending(path: "\(session).choice.json")
        try? file(["session_id": session, "reason": "choice", "since": Date().timeIntervalSince1970])
            .write(to: choiceFile)
        monitor.dismissFollowUp(session: session)
        monitor.dismissFollowUp(session: "../escape")
        settle()
        suite.expect(!FileManager.default.fileExists(atPath: choiceFile.path)
                        && FileManager.default.fileExists(atPath: folder.appending(path: "\(session).\(call).json").path)
                        && monitor.requests.map(\.session) == [session],
                     "dismissing a next step removes only its file and keeps the session's question")

        watched = otherFolder
        monitor.use(folder: watched)
        let rightAfter = monitor.requests.isEmpty
        settle()
        suite.expect(beforeSwitch == [session] && rightAfter && monitor.requests.isEmpty
                        && monitor.isRunning && monitor.folder == otherFolder && refreshed,
                     "switching profiles drops the old profile's waits at once and watches the new folder")
        monitor.stop()

        // A click opens the Claude app's chat that runs the session
        let chats = folder.deletingLastPathComponent()
            .appending(path: "vorssaint-claude-chats-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: chats) }
        let workspace = chats.appending(path: "account/workspace", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let cli = UUID().uuidString.lowercased()
        func chat(_ id: String, _ fields: [String: Any], age: TimeInterval) {
            let url = workspace.appending(path: "\(id).json")
            let data = try? JSONSerialization.data(withJSONObject: fields.merging(["sessionId": id]) { $1 })
            try? data?.write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        chat("local_old", ["cliSessionId": cli, "lastActivityAt": 1], age: 500)
        chat("local_new", ["lastAssistantCliSessionId": cli, "lastActivityAt": 5, "title": "  Fix the\nisland  "], age: 100)
        chat("local_gone", ["cliSessionId": cli, "isArchived": true], age: 10)
        chat("local_bad id", ["cliSessionId": cli], age: 10)
        chat("local_other", ["cliSessionId": UUID().uuidString], age: 1)
        suite.expect(AgentInputSupport.claudeChat(forSession: cli.uppercased(), folder: chats) == "local_new"
                        && AgentInputSupport.claudeChat(forSession: UUID().uuidString, folder: chats) == nil
                        && AgentInputSupport.claudeChat(forSession: "../\(cli)", folder: chats) == nil,
                     "a session finds its most recent unarchived chat in the Claude app, and nothing else")
        suite.expect(AgentInputSupport.chatLink("local_new")?.absoluteString
                        == "claude://code/continue?session=local_new&source=desktop_action"
                        && AgentInputSupport.chatLink("local_x&y=z") == nil,
                     "the chat link names only a valid chat id")
        let terminal = "com.apple.Terminal"
        suite.expect(AgentInputSupport.openTarget(session: cli, app: nil, folder: chats)
                        == .chat(AgentInputSupport.chatLink("local_new")!)
                        && AgentInputSupport.openTarget(session: cli, app: AgentInputSupport.claudeAppBundleID, folder: chats)
                        == .chat(AgentInputSupport.chatLink("local_new")!)
                        && AgentInputSupport.openTarget(session: cli, app: terminal, folder: chats) == .app(terminal)
                        && AgentInputSupport.openTarget(session: UUID().uuidString, app: nil, folder: chats) == .app(nil)
                        && AgentInputSupport.openTarget(session: "agent-a1b2", app: nil, folder: chats) == .app(nil)
                        && AgentInputSupport.openTarget(session: nil, app: nil, folder: chats)
                        == .lastChat(AgentInputSupport.lastChatLink!),
                     "a click opens the session's chat, the app it runs in, or with no session the last chat")
        let freshCLI = UUID().uuidString.lowercased()
        chat("local_fresh", ["cliSessionId": freshCLI, "cwd": "/Users/me/Projects/Fresh", "title": "Fresh chat",
                             "lastActivityAt": Int(Date().addingTimeInterval(-120).timeIntervalSince1970 * 1000)], age: 60)
        let seeded = AgentInputSupport.recentClaudeChats(since: Date().addingTimeInterval(-AgentRecentSessions.window),
                                                         folder: chats)
        suite.expect(seeded.map(\.session) == [freshCLI] && seeded.first?.project == "Fresh"
                        && seeded.first?.title == "Fresh chat"
                        && AgentInputSupport.claudeChatTitle(forSession: cli, folder: chats) == "Fix the island"
                        && AgentInputSupport.chatTitle("   ") == nil,
                     "chats the Claude app ran in the last minutes are found, by their folder's name")
        let newFile = AgentInputSupport.claudeChatFile(forSession: cli, folder: chats)
        let openBefore = newFile.map(AgentInputSupport.chatIsOpen) == true
            && seeded.first?.chatFile.map(AgentInputSupport.chatIsOpen) == true
            && !AgentInputSupport.chatIsOpen(workspace.appending(path: "local_gone.json"))
        if let newFile { try? FileManager.default.removeItem(at: newFile) }
        suite.expect(newFile?.lastPathComponent == "local_new.json" && openBefore
                        && newFile.map(AgentInputSupport.chatIsOpen) == false,
                     "a finished row knows its chat's file, and a deleted or archived chat reads as closed")
        let forgetting = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher(), chatIsOpen: { _ in false })
        forgetting.add([.init(session: cli, project: "A", ended: Date(), chatFile: newFile),
                        .init(session: freshCLI, project: "B", ended: Date())])
        forgetting.dropClosedChats()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        suite.expect(forgetting.finished.map(\.session) == [freshCLI],
                     "a finished row whose chat was deleted goes")
        let lookedUp = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher(),
                                           chatFile: { $0 == cli ? newFile ?? chats : nil })
        lookedUp.update(live: [liveSession(cli), liveSession(freshCLI)])
        lookedUp.update(live: [])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        suite.expect(lookedUp.finished.map(\.session) == [cli] && lookedUp.finished.first?.chatFile != nil,
                     "a session that finishes stays listed only while it has a chat in the Claude app")
        let waitingIDs = PassthroughSubject<[String], Never>()
        let titled = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher(),
                                         waiting: waitingIDs.eraseToAnyPublisher(),
                                         title: { $0 == cli ? "Working chat" : $0 == freshCLI ? "Asking chat" : nil })
        titled.update(live: [liveSession(cli)])
        waitingIDs.send([freshCLI])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        suite.expect(titled.titles == [cli: "Working chat", freshCLI: "Asking chat"],
                     "working and waiting sessions are named by their chat's title in the Claude app")
        var lookups = 0
        let untitled = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher(),
                                           title: { _ in lookups += 1; return nil })
        for _ in 0..<5 {
            untitled.update(live: [liveSession(cli)])
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        suite.expect(lookups == 1 && untitled.titles.isEmpty,
                     "a session with no title is looked for once a minute, not at every change")
        let dismissing = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher())
        let gone = AgentRecentSessions.Finished(session: cli, project: "A", ended: Date(), chatFile: chats)
        dismissing.add([gone])
        dismissing.forget(session: cli)
        dismissing.add([gone])
        let stayedOut = dismissing.finished.isEmpty
        dismissing.update(live: [liveSession(cli)])
        dismissing.update(live: [])
        suite.expect(stayedOut && dismissing.finished.map(\.session) == [cli],
                     "a row whose chat a click found gone stays out until the session works again")

        // Sessions that finish stay listed by name for a while
        let recent = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher())
        let first = UUID().uuidString.lowercased(), second = UUID().uuidString.lowercased()
        func liveSession(_ id: String, _ provider: AgentProvider = .claude) -> AgentLiveSession {
            AgentLiveSession(id: "/logs/\(id).jsonl", provider: provider, started: Date(), lastActivity: Date(),
                             model: "", project: "P-\(id.prefix(4))", tokens: AgentTokens(), cost: 0)
        }
        let start = Date()
        recent.update(live: [liveSession(first), liveSession(second), liveSession(UUID().uuidString, .codex),
                             liveSession("\(first)#agent")], now: start)
        let noneYet = recent.finished.isEmpty
        recent.update(live: [liveSession(second)], now: start.addingTimeInterval(10))
        let afterFirst = recent.finished.map(\.session)
        recent.update(live: [], now: start.addingTimeInterval(20))
        let afterBoth = recent.finished.map(\.session)
        recent.update(live: [liveSession(first)], now: start.addingTimeInterval(30))
        let resumed = recent.finished.map(\.session)
        recent.update(live: [], now: start.addingTimeInterval(30 + AgentRecentSessions.window + 1))
        let late = AgentRecentSessions(snapshots: Empty().eraseToAnyPublisher())
        let lateNow = Date()
        late.update(live: [liveSession(first)], now: lateNow)
        late.add([.init(session: first, project: "A", ended: lateNow.addingTimeInterval(-60)),
                  .init(session: second, project: "B", ended: lateNow.addingTimeInterval(-60)),
                  .init(session: "old", project: "C", ended: lateNow.addingTimeInterval(-AgentRecentSessions.window - 1))],
                 now: lateNow)
        suite.expect(late.finished.map(\.session) == [second],
                     "chats that finished before watching began are listed, unless working now or too old")
        suite.expect(noneYet && afterFirst == [first] && afterBoth == [second, first] && resumed == [second]
                        && recent.finished.map(\.session) == [first],
                     "finished Claude sessions list newest first, leave when working again and age out")
        suite.expect(NotchAgentSupport.clampedNowRows(0) == 1 && NotchAgentSupport.clampedNowRows(9) == 5
                        && NotchAgentSupport.height(of: [NotchAgentTile(card: .live, provider: nil, nowRows: 2)]) == 106
                        && NotchAgentSupport.height(of: [NotchAgentTile(card: .live, provider: nil, nowRows: 4)]) == 170,
                     "the Now card keeps room for the rows chosen in Settings")

        ClaudeHookSetupContract.run(suite)
        AgentDotAnimationContract.run(suite)

        // The strip's words
        let strings = FeatureStrings.agentInput(.enUS)
        suite.expect(strings.waiting(count: 1) == "Needs you" && strings.waiting(count: 2) == "2 need you"
                        && strings.noticeTitle("Claude") == "Claude needs you"
                        && strings.reason(.permission) == "Permission"
                        && strings.reason(.choice) == "Follow-up"
                        && strings.tag(.choice) == "Next step" && strings.tag(.question) == "Needs you",
                     "the strip and notice read Needs you, 2 need you and Claude needs you")
        for language in AppLanguage.allCases {
            let s = FeatureStrings.agentInput(language)
            let values = [s.needsYou, s.needYouFormat, s.noticeTitleFormat, s.question, s.permission, s.waitingFormat,
                          s.nextStep, s.followUp, s.followUpTitle, s.followUpCaption, s.openInClaude, s.dismiss]
            suite.expect(values.allSatisfy { !$0.isEmpty }
                            && s.needYouFormat.contains("%d") && s.noticeTitleFormat.contains("%@")
                            && s.waitingFormat.contains("%@"),
                         "agent input strings are complete in \(language.rawValue)")
        }
    }
}

enum ClaudeHookSetupContract {
    static func run(_ suite: TestSuite) {
        let script = URL(fileURLWithPath: "/Users/me/.claude/vorssaint/needs-input-hook.sh")
        let theirs: [String: Any] = [
            "theme": "auto",
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "'/opt/bartender/hook.sh' Idle"]]]],
                "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "lint"]]]],
            ],
        ]
        func same(_ a: [String: Any], _ b: [String: Any]) -> Bool { NSDictionary(dictionary: a).isEqual(to: b) }

        // Merging into the person's settings
        let added = ClaudeHookSetup.adding(to: theirs, script: script) ?? [:]
        let hooks = added["hooks"] as? [String: Any] ?? [:]
        suite.expect(ClaudeHookSetup.isConnected(added, script: script) && !ClaudeHookSetup.isConnected(theirs, script: script),
                     "setting up adds every needed hook")
        suite.expect((added["theme"] as? String) == "auto"
                        && (hooks["Stop"] as? [Any])?.count == 2 && (hooks["PreToolUse"] as? [Any])?.count == 3,
                     "the person's own settings and other apps' hooks stay beside Vorssaint's")
        suite.expect(same(ClaudeHookSetup.adding(to: added, script: script) ?? [:], added),
                     "setting up again adds nothing twice")
        suite.expect(same(ClaudeHookSetup.removing(from: added), theirs),
                     "removing gives the settings back exactly as they were")
        suite.expect(same(ClaudeHookSetup.removing(from: theirs), theirs) && same(ClaudeHookSetup.removing(from: [:]), [:]),
                     "removing leaves settings without Vorssaint's hooks alone")
        let oddHooks: [String: Any] = ["theme": "auto", "hooks": "managed elsewhere"]
        let oddEvent: [String: Any] = ["hooks": ["Stop": ["command": "'/opt/bartender/hook.sh' Idle"],
                                                 "PreToolUse": [["matcher": "Bash", "hooks": []]]]]
        suite.expect(ClaudeHookSetup.adding(to: oddHooks, script: script) == nil
                        && ClaudeHookSetup.adding(to: oddEvent, script: script) == nil
                        && same(ClaudeHookSetup.removing(from: oddHooks), oddHooks)
                        && same(ClaudeHookSetup.removing(from: oddEvent), oddEvent),
                     "settings in a shape this version does not know are never rewritten")
        let quoted = ClaudeHookSetup.command(script: URL(fileURLWithPath: "/Users/o'neil/hook.sh"), action: "set")
        suite.expect(quoted == "'/Users/o'\\''neil/hook.sh' set \(ClaudeHookSetup.marker)",
                     "a home folder with a quote in it stays one argument")

        // Files, in a home folder of its own
        let home = FileManager.default.temporaryDirectory
            .appending(path: "vorssaint-hook-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let standard = ClaudeAccountProfile()
        let settingsURL = ClaudeHookSetup.settingsURL(home: home, profile: standard)
        try? FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: theirs).write(to: settingsURL)
        suite.expect(ClaudeHookSetup.status(home: home, profile: standard) == .notConnected, "a fresh Mac is not connected")
        let connected = (try? ClaudeHookSetup.connect(home: home, profile: standard)) != nil
        let scriptPath = ClaudeHookSetup.scriptURL(home: home, profile: standard).path
        suite.expect(connected && ClaudeHookSetup.status(home: home, profile: standard) == .connected
                        && FileManager.default.isExecutableFile(atPath: scriptPath)
                        && FileManager.default.fileExists(atPath: settingsURL.deletingLastPathComponent()
                            .appending(path: "settings.json.before-vorssaint").path),
                     "Set up writes the script, connects Claude Code and keeps a backup")

        // An older Vorssaint's script is brought up to date, settings untouched
        let settingsBefore = try? Data(contentsOf: settingsURL)
        try? "#!/bin/bash\n# older\n".write(toFile: scriptPath, atomically: true, encoding: .utf8)
        let olderStatus = ClaudeHookSetup.status(home: home, profile: standard)
        let refreshedScript = ClaudeHookSetup.refreshScript(home: home, profile: standard)
        suite.expect(olderStatus == .notConnected && refreshedScript
                        && (try? String(contentsOfFile: scriptPath, encoding: .utf8)) == ClaudeHookSetup.scriptSource
                        && FileManager.default.isExecutableFile(atPath: scriptPath)
                        && (try? Data(contentsOf: settingsURL)) == settingsBefore
                        && ClaudeHookSetup.status(home: home, profile: standard) == .connected
                        && !ClaudeHookSetup.refreshScript(home: home, profile: standard),
                     "an out-of-date script that the settings still run is rewritten, and settings.json is left alone")

        // The script itself, as Claude Code runs it
        func hook(_ action: String, _ json: String, app: String = "com.anthropic.claudefordesktop") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: scriptPath)
            process.arguments = [action]
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = home.path
            environment["__CFBundleIdentifier"] = app
            process.environment = environment
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            input.fileHandleForWriting.write(Data(json.utf8))
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        let session = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
        let folder = AgentInputSupport.folder(home: home, profile: standard)
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","cwd":"/Users/me/My \"app\""}"#)
        let written = AgentInputSupport.read(folder: folder, now: Date()).requests.first
        suite.expect(written?.session == session && written?.reason == .question
                        && written?.cwd == #"/Users/me/My "app""# && written?.app == "com.anthropic.claudefordesktop",
                     "the script records a question with its folder and app")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"Notification","message":"Claude is waiting for your input"}"#)
        hook("clear", #"{"session_id":"\#(session)"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty,
                     "answering clears the wait")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"Notification","message":"Claude is waiting for your input"}"#)
        hook("set", #"{"session_id":"../../escape","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty
                        && !FileManager.default.fileExists(atPath: home.appending(path: ".claude/escape.json").path),
                     "an idle reminder is not a wait, and a malformed session never becomes a path")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","cwd":""}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.first?.reason == .permission,
                     "a permission prompt records a permission wait")
        hook("reset", #"{"session_id":"\#(session)"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty,
                     "a new prompt clears the wait")

        // A question in the Claude app's next-step box waits from the turn's end
        let nextStep = #"{"session_id":"\#(session)","hook_event_name":"PreToolUse","tool_name":"mcp__ccd_turn__wrap_up","cwd":"/Users/me/app","tool_input":{"recap":"Built.","ask":"Should I push it?"}}"#
        hook("choice", nextStep)
        hook("clear", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty,
                     "a next-step question is no wait while the turn still runs")
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop","cwd":"/Users/me/app"}"#)
        let choice = AgentInputSupport.read(folder: folder, now: Date()).requests.first
        suite.expect(choice?.reason == .choice && choice?.tool == "next-step" && choice?.project == "app",
                     "a turn ending on a next-step question waits for a choice")
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty,
                     "a later turn ending without one clears it")
        hook("choice", nextStep)
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#)
        hook("choice", #"{"session_id":"\#(session)","hook_event_name":"PreToolUse","tool_input":{"recap":"Done."}}"#)
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty
                        && !FileManager.default.fileExists(atPath: folder.appending(path: ".\(session).choice").path),
                     "choosing clears the wait, and a next-step box with no question is no wait")
        hook("choice", nextStep)
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#)
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty,
                     "a prompt sent before the turn ends drops the pending question")

        // A tool finishing ends only its own wait
        func waiting() -> Bool { !AgentInputSupport.read(folder: folder, now: Date()).requests.isEmpty }
        hook("clear", #"{"session_id":"\#(session)"}"#)
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_ask","tool_input":{"questions":[]}}"#)
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Read","tool_use_id":"toolu_read","tool_input":{"file_path":"/tmp/a"}}"#)
        let afterUnrelated = waiting()
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUseFailure","tool_name":"AskUserQuestion","tool_use_id":"toolu_ask","tool_input":{"questions":[]}}"#)
        suite.expect(afterUnrelated && !waiting(),
                     "a question waits through another tool finishing first and ends when its own call does")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -r build"}}"#)
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"toolu_other","tool_input":{"command":"ls"}}"#)
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Grep","tool_use_id":"toolu_grep","tool_input":{"command":"rm -r build"}}"#)
        let afterOthers = waiting()
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"toolu_rm","tool_input":{"command":"rm -r build"}}"#)
        suite.expect(afterOthers && !waiting(),
                     "a permission waits through other calls, even of the same tool, and ends when the asked call finishes")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make"}}"#)
        hook("clear", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        suite.expect(!waiting(), "the turn ending clears any wait")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission"}"#)
        suite.expect(AgentInputSupport.read(folder: folder, now: Date()).requests.first?.reason == .permission,
                     "a permission notification alone still records a wait")
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Read","tool_use_id":"toolu_read","tool_input":{"file_path":"/tmp/a"}}"#)
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{}}"#)
        suite.expect(waiting(), "a wait with no call to match survives tools finishing")
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        hook("done", #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"toolu_ls","tool_input":{"command":"ls"}}"#)
        let notice = folder.appending(path: "\(session).notice.json")
        suite.expect(FileManager.default.fileExists(atPath: notice.path) && waiting(),
                     "a wait with no call survives another call waiting and finishing")
        hook("clear", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#)
        suite.expect(!waiting(), "a new prompt ends a wait no call matched")

        // Two calls waiting at once stay apart, finished in either order
        let ask = #"{"session_id":"\#(session)","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_ask2","tool_input":{"questions":[]}}"#
        let askDone = ask.replacingOccurrences(of: "PreToolUse", with: "PostToolUse")
        let make = #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make"}}"#
        let makeDone = #"{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","tool_use_id":"toolu_make","tool_input":{"command":"make"}}"#
        for (first, second) in [(makeDone, askDone), (askDone, makeDone)] {
            hook("set", ask)
            hook("set", make)
            let both = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
                .filter { $0.hasSuffix(".json") }.count == 2
            hook("done", first)
            let afterFirst = waiting()
            hook("done", second)
            suite.expect(both && afterFirst && !waiting(),
                         "two waiting calls keep their own files and the session waits until both finish")
        }

        // Identical permission requests each wait until their own call finishes
        hook("set", make)
        hook("set", make)
        let copies = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
            .filter { $0.hasSuffix(".json") }.count == 2
        hook("done", makeDone)
        let afterOne = waiting()
        hook("done", makeDone)
        suite.expect(copies && afterOne && !waiting(),
                     "two identical requests keep two copies, and finishing one leaves the other waiting")
        var raced = true
        for _ in 0..<10 {
            hook("set", make)
            hook("set", make)
            let together = [Process(), Process()]
            for process in together {
                process.executableURL = URL(fileURLWithPath: scriptPath)
                process.arguments = ["done"]
                var environment = ProcessInfo.processInfo.environment
                environment["HOME"] = home.path
                process.environment = environment
                let input = Pipe()
                process.standardInput = input
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try? process.run()
                input.fileHandleForWriting.write(Data(makeDone.utf8))
                try? input.fileHandleForWriting.close()
            }
            together.forEach { $0.waitUntilExit() }
            if waiting() { raced = false; hook("clear", #"{"session_id":"\#(session)"}"#) }
        }
        suite.expect(raced, "two identical calls finishing together each end one copy")

        // A next-step question waits once the turn ends, until the next prompt
        hook("choice", #"{"session_id":"\#(session)","tool_input":{"recap":"Done."}}"#)
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        let summaryOnly = waiting()
        hook("set", make)
        hook("choice", #"{"session_id":"\#(session)","tool_input":{"ask":"Push it?"}}"#)
        hook("stop", #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#)
        let chosen = AgentInputSupport.read(folder: folder, now: Date()).requests
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#)
        suite.expect(!summaryOnly && chosen.count == 1 && chosen.first?.reason == .choice && !waiting(),
                     "a next-step question replaces the turn's waits when it ends and the next prompt clears it")

        // A question's own permission prompt is the same wait
        hook("set", ask)
        hook("set", #"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[]}}"#)
        let oneFile = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
            .filter { $0.hasSuffix(".json") }.count == 1
        hook("done", askDone)
        suite.expect(oneFile && !waiting(), "a question's permission prompt adds no second wait, so answering ends it")

        // The app a session runs in, noted at each prompt for a click on it
        let apps = AgentInputSupport.appsFolder(home: home, profile: standard)
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#, app: "com.stacki.editor")
        let noted = AgentInputSupport.hostApp(forSession: session, folder: apps)
        let wasWaiting = waiting()
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#, app: "bad id; rm -rf")
        let keptOnBadID = AgentInputSupport.hostApp(forSession: session, folder: apps)
        suite.expect(noted == "com.stacki.editor" && keptOnBadID == "com.stacki.editor" && !wasWaiting
                        && AgentInputSupport.openTarget(session: session, app: noted) == .app("com.stacki.editor")
                        && (try? FileManager.default.contentsOfDirectory(atPath: apps.path))?.count == 1,
                     "a prompt notes the app its session runs in, apart from the waits, and ignores a malformed app id")
        let oldNote = Date().addingTimeInterval(AgentInputSupport.hostAppKeptFor + 60)
        let other = "1f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
        hook("reset", #"{"session_id":"\#(other)","hook_event_name":"UserPromptSubmit"}"#, app: "com.apple.Terminal")
        suite.expect(AgentInputSupport.hostApp(forSession: other, folder: apps, now: oldNote) == nil
                        && AgentInputSupport.hostApp(forSession: "not-a-session", folder: apps) == nil,
                     "a week-old note or a malformed session names no app")
        hook("reset", #"{"session_id":"\#(other)","hook_event_name":"SessionEnd"}"#, app: "com.apple.Terminal")
        let keptAtEnd = AgentInputSupport.hostApp(forSession: other, folder: apps)
        // Pruning removes only the hook's own week-old files, never a stranger's.
        let stranger = apps.appending(path: "notes.txt")
        try? "keep".write(to: stranger, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: stranger.path)
        let elsewhere = home.appending(path: "elsewhere", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let precious = elsewhere.appending(path: other)
        try? "com.apple.Terminal".write(to: precious, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: precious.path)
        let linkedApps = home.appending(path: "linked-apps", directoryHint: .isDirectory)
        try? FileManager.default.createSymbolicLink(at: linkedApps, withDestinationURL: elsewhere)
        AgentInputSupport.pruneHostApps(folder: linkedApps, now: Date())
        AgentInputSupport.pruneHostApps(folder: apps, now: oldNote)
        suite.expect(keptAtEnd == "com.apple.Terminal"
                        && AgentInputSupport.hostApp(forSession: other, folder: apps) == nil
                        && AgentInputSupport.hostApp(forSession: session, folder: apps) == nil
                        && FileManager.default.fileExists(atPath: stranger.path)
                        && FileManager.default.fileExists(atPath: precious.path),
                     "a session's end keeps its note for its row, a week-old note is pruned, and pruning leaves other files and linked folders alone")
        for leftover in [stranger, linkedApps, elsewhere] { try? FileManager.default.removeItem(at: leftover) }
        hook("reset", #"{"session_id":"\#(session)","hook_event_name":"UserPromptSubmit"}"#, app: "com.stacki.editor")

        hook("set", make)
        let disconnected = (try? ClaudeHookSetup.disconnect(home: home, profile: standard)) != nil
        let after = ClaudeHookSetup.readSettings(at: settingsURL) ?? [:]
        suite.expect(disconnected && ClaudeHookSetup.status(home: home, profile: standard) == .notConnected && same(after, theirs)
                        && !FileManager.default.fileExists(atPath: scriptPath)
                        && (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true
                        && !FileManager.default.fileExists(atPath: apps.path),
                     "Remove restores the settings, removes the script and the app notes, and empties the waits folder it keeps")
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: scriptPath).deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? "# older\n".write(toFile: scriptPath, atomically: true, encoding: .utf8)
        suite.expect(!ClaudeHookSetup.refreshScript(home: home, profile: standard)
                        && (try? String(contentsOfFile: scriptPath, encoding: .utf8)) == "# older\n",
                     "a script the settings no longer run is never rewritten")
        var partial = theirs
        partial["hooks"] = ["PostToolUse": [["hooks": [["type": "command",
                                                        "command": ClaudeHookSetup.command(script: URL(fileURLWithPath: scriptPath), action: "clear")]]]]]
        try? JSONSerialization.data(withJSONObject: partial).write(to: settingsURL)
        suite.expect(!ClaudeHookSetup.refreshScript(home: home, profile: standard)
                        && (try? String(contentsOfFile: scriptPath, encoding: .utf8)) == "# older\n",
                     "a script run by an older set of entries waits for Set up instead of being rewritten")
        try? FileManager.default.removeItem(atPath: scriptPath)

        // A settings file linked from a dotfiles folder stays a link
        let dotfiles = home.appending(path: "dotfiles-settings.json")
        try? Data(#"{"model":"opus"}"#.utf8).write(to: dotfiles)
        try? FileManager.default.removeItem(at: settingsURL)
        try? FileManager.default.removeItem(at: settingsURL.deletingLastPathComponent().appending(path: "settings.json.before-vorssaint"))
        try? FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: dotfiles)
        let linkedConnected = (try? ClaudeHookSetup.connect(home: home, profile: standard)) != nil
        let stillLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path)) == dotfiles.path
        let backupData = try? Data(contentsOf: settingsURL.deletingLastPathComponent().appending(path: "settings.json.before-vorssaint"))
        suite.expect(linkedConnected && stillLink
                        && ClaudeHookSetup.isConnected(ClaudeHookSetup.readSettings(at: dotfiles) ?? [:],
                                                       script: URL(fileURLWithPath: scriptPath))
                        && backupData == Data(#"{"model":"opus"}"#.utf8),
                     "Set up writes a linked settings file where it lives, keeps the link and backs up its contents")
        try? ClaudeHookSetup.disconnect(home: home, profile: standard)
        let missingTarget = home.appending(path: "dotfiles-new/settings.json")
        try? FileManager.default.removeItem(at: settingsURL)
        try? FileManager.default.createSymbolicLink(atPath: settingsURL.path, withDestinationPath: "../dotfiles-new/settings.json")
        let missingConnected = (try? ClaudeHookSetup.connect(home: home, profile: standard)) != nil
        suite.expect(missingConnected
                        && (try? FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path)) == "../dotfiles-new/settings.json"
                        && ClaudeHookSetup.isConnected(ClaudeHookSetup.readSettings(at: missingTarget) ?? [:],
                                                       script: URL(fileURLWithPath: scriptPath)),
                     "a link to a settings file not created yet stays a link, and the file is made where it points")
        try? ClaudeHookSetup.disconnect(home: home, profile: standard)
        try? FileManager.default.removeItem(at: settingsURL)
        try? JSONSerialization.data(withJSONObject: theirs).write(to: settingsURL)

        try? Data("{ not json".utf8).write(to: settingsURL)
        let refused = (try? ClaudeHookSetup.connect(home: home, profile: standard)) == nil
        suite.expect(refused && ClaudeHookSetup.status(home: home, profile: standard) == .unreadable
                        && (try? String(contentsOf: settingsURL, encoding: .utf8)) == "{ not json",
                     "a settings file that is not JSON is never changed")
        let odd = #"{"hooks":{"Stop":{"command":"elsewhere"}}}"#
        try? Data(odd.utf8).write(to: settingsURL)
        let refusedOdd = (try? ClaudeHookSetup.connect(home: home, profile: standard)) == nil
        suite.expect(refusedOdd && (try? String(contentsOf: settingsURL, encoding: .utf8)) == odd,
                     "Set up reports a failure and leaves a settings file in an unknown shape untouched")

        // Another Claude profile keeps its own hook and waits
        let work = home.appending(path: ".claude-work", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? Data("{}".utf8).write(to: work.appending(path: ".claude.json"))
        let profile = ClaudeAccountProfile(directory: work.path)
        try? Data("{}".utf8).write(to: settingsURL)
        let workConnected = (try? ClaudeHookSetup.connect(home: home, profile: profile)) != nil
        suite.expect(workConnected && ClaudeHookSetup.status(home: home, profile: profile) == .connected
                        && ClaudeHookSetup.status(home: home, profile: standard) == .notConnected
                        && ClaudeHookSetup.settingsURL(home: home, profile: profile).path == work.appending(path: "settings.json").path
                        && AgentInputSupport.folder(home: home, profile: profile).path
                            == work.appending(path: "vorssaint/needs-input").path
                        && ClaudeHookSetup.knownProfiles(home: home, selected: profile).map(\.directory) == ["", work.path],
                     "Set up installs in the selected profile only, its waits sit there, and uninstalling knows both")
        let workHook = ClaudeHookSetup.scriptURL(home: home, profile: profile)
        let process = Process()
        process.executableURL = workHook
        process.arguments = ["set"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        input.fileHandleForWriting.write(Data(#"{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#.utf8))
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        suite.expect(AgentInputSupport.read(folder: AgentInputSupport.folder(home: home, profile: profile), now: Date()).requests.count == 1
                        && AgentInputSupport.read(folder: AgentInputSupport.folder(home: home, profile: standard), now: Date()).requests.isEmpty,
                     "the profile's hook writes its waits beside itself, not in the default profile")
        let workRemoved = (try? ClaudeHookSetup.disconnect(home: home, profile: profile)) != nil
        suite.expect(workRemoved && ClaudeHookSetup.status(home: home, profile: profile) == .notConnected
                        && !FileManager.default.fileExists(atPath: workHook.path),
                     "Remove clears the selected profile's hook")
    }
}

enum AgentDotAnimationContract {
    static func run(_ suite: TestSuite) {
        let all = AgentDotAnimation.all
        suite.expect(AgentDotAnimation.thinking.map(\.id) == ["bloom", "snake", "sweep", "gears", "equalizer", "rain", "twinkle"]
                        && Set(all.map(\.id)).count == all.count,
                     "the thinking animations keep the designer's order and every id is unique")
        for dots in all {
            let shaped = dots.frames.allSatisfy { frame in
                frame.count == dots.rows && frame.allSatisfy { $0.count == dots.columns && $0.allSatisfy("012".contains) }
            }
            suite.expect(shaped && dots.rows > 0 && dots.columns > 0 && dots.frames.indices.contains(dots.still)
                            && (6...12).contains(dots.fps),
                         "\(dots.id) has same-sized frames of 0, 1 and 2, a still frame and a calm frame rate")
        }
        let bloom = AgentDotAnimation.bloom
        suite.expect(bloom.frameIndex(elapsed: 0) == 0 && bloom.frameIndex(elapsed: 0.35) == 3
                        && bloom.frameIndex(elapsed: bloom.duration + 0.15) == 1,
                     "a looping animation steps at its own pace and starts over")
        let done = AgentDotAnimation.done
        suite.expect(!done.loops && done.frameIndex(elapsed: 60) == done.frames.count - 1,
                     "the done tick plays once and holds its last frame")
        let start = Date(timeIntervalSince1970: 1_000)
        let doneDates = Array(IteratorSequence(done.frameDates(from: start, start: start)))
        let lateDates = Array(IteratorSequence(done.frameDates(from: start.addingTimeInterval(60), start: start)))
        let bloomDates = bloom.frameDates(from: start.addingTimeInterval(60), start: start)
        let laterBloom = (0..<100).compactMap { _ in bloomDates.next() }
        suite.expect(doneDates.count == done.frames.count && doneDates.first == start
                        && lateDates.isEmpty && laterBloom.count == 100
                        && laterBloom.first.map { $0 <= start.addingTimeInterval(60) } == true,
                     "the done tick schedules one update per frame and none once finished, while a looping animation keeps going")
        suite.expect(AgentDotAnimation.question.level(frame: 0, column: 2, row: 4) == 1
                        && AgentDotAnimation.question.level(frame: 1, column: 2, row: 4) == 0
                        && AgentDotAnimation.nextStep.level(frame: 1, column: 0, row: 2) == AgentDotAnimation.dimLevel
                        && AgentDotAnimation.question.level(frame: 0, column: 0, row: 0) == 0
                        && AgentDotAnimation.question.level(frame: 99, column: 9, row: 9) == 0,
                     "dots are on, dim or off, and anything outside the grid is off")
        suite.expect(AgentDotAnimation.forNotice(symbol: AgentDotAnimation.done.noticeSymbol) == done
                        && AgentDotAnimation.forNotice(symbol: "sparkle") == nil
                        && AgentDotAnimation.forNotice(symbol: "agentdots.unknown") == nil,
                     "a notice finds its dots by symbol, and an ordinary symbol stays a symbol")
        let defaults = UserDefaults(suiteName: "com.vorssaint.tests.agent-dots")!
        defaults.removePersistentDomain(forName: "com.vorssaint.tests.agent-dots")
        suite.expect(AgentDotAnimation.chosenThinking(in: defaults) == nil, "the classic mark stays the default")
        defaults.set("rain", forKey: DefaultsKey.notchAgentsAnimation)
        suite.expect(AgentDotAnimation.chosenThinking(in: defaults)?.id == "rain", "a chosen animation replaces it")
        defaults.set("question", forKey: DefaultsKey.notchAgentsAnimation)
        suite.expect(AgentDotAnimation.chosenThinking(in: defaults) == nil,
                     "only a thinking animation can be chosen for working")
        let strings = FeatureStrings.agentInput(.enUS)
        suite.expect(AgentDotAnimation.thinking.allSatisfy { strings.animationName($0.id) != strings.classic }
                        && strings.animationName(AgentDotAnimation.classicID) == strings.classic,
                     "every thinking animation has a name of its own in the settings")
    }
}
