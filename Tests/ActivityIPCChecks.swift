import Foundation
import Darwin
import UserNotifications

@main
struct ActivityIPCChecks {
    private static func checkDelayedReadAfterFastTurn() {
        var receipts = ThreadActivityReadReceipts()
        var completed = [String](), read = [String]()
        let monitor = ThreadActivityMonitor { _, _ in }
        monitor.onCompletion = {
            completed.append($0.latestTurn!.id)
            receipts.markCompleted($0)
        }
        monitor.onRead = {
            read.append($0.latestTurn!.id)
            receipts.acknowledgeExternally($0)
        }
        func snapshot(_ id: String, confirmed: Bool, unread: Bool = false) {
            let now = Date().timeIntervalSince1970
            let row = ThreadActivity(id: "fast", title: "", runtime: "idle",
                latestTurn: ThreadTurnState(key: id, id: id, status: "completed", startedAtMs: now * 1000),
                unread: unread, updatedAt: now)
            monitor.testHookHistorySnapshot(.init(activities: [row], readIDs: confirmed ? ["fast"] : [], archivedIDs: []))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        for turn in ["first", "second"] {
            snapshot(turn, confirmed: false)
            precondition(receipts.visibleRows([]).first?.latestTurn?.id == turn)
            if turn == "second" {
                let lateRead = ThreadActivity(id: "fast", title: "", runtime: "idle",
                    latestTurn: ThreadTurnState(key: "first", id: "first", status: "completed"),
                    unread: false, updatedAt: Date().timeIntervalSince1970)
                receipts.acknowledgeExternally(lateRead)
                precondition(receipts.visibleRows([]).first?.latestTurn?.id == turn,
                             "The prior receipt cannot consume a newer completion")
            }
            snapshot(turn, confirmed: true)
            snapshot(turn, confirmed: false)
            snapshot(turn, confirmed: false, unread: true)
            snapshot(turn, confirmed: true)
            precondition(receipts.visibleRows([]).isEmpty, "A late affirmative read must clear the pinned completion")
        }
        precondition(completed == ["first", "second"] && read == completed, "Exactly one read per fast turn")

        snapshot("third", confirmed: false)
        let newer = ThreadActivity(id: "fast", title: "", runtime: "idle",
            latestTurn: ThreadTurnState(key: "fourth", id: "fourth", status: "interrupted",
                startedAtMs: Date().timeIntervalSince1970 * 1000 + 1000),
            unread: false, updatedAt: Date().timeIntervalSince1970 + 1)
        receipts.acknowledgeExternally(newer)
        precondition(receipts.visibleRows([]).isEmpty, "Reading a proven later turn supersedes an older pinned row")

        snapshot("fifth", confirmed: false)
        let running = ThreadActivity(id: "fast", title: "", runtime: "active",
            latestTurn: ThreadTurnState(key: "sixth", id: "sixth", status: "inProgress"),
            unread: false, updatedAt: Date().timeIntervalSince1970 + 2)
        let advanced = CodexHistoryActivity.Snapshot(activities: [running], readIDs: [], archivedIDs: [],
                                                    previousReadTurnIDs: ["fast": "fifth"])
        monitor.testHookHistorySnapshot(advanced)
        monitor.testHookHistorySnapshot(advanced)
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        precondition(read.filter { $0 == "fifth" }.count == 1, "An exact receipt can arrive as the next turn starts")

        var withdrawn: [String] = []
        monitor.onArchive = { withdrawn.append($0) }
        var resumed = newer
        resumed.latestTurn?.status = "completed"
        monitor.testHookHistorySnapshot(.init(activities: [resumed], readIDs: [], archivedIDs: [], resumedIDs: ["fast"]))
        monitor.testHookHistorySnapshot(.init(activities: [], readIDs: [], archivedIDs: []))
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        precondition(withdrawn == ["fast"], "Drop a resumed title when the next user turn cannot be verified")
        print("PASS: a delayed read clears each fast completion once")
    }

    static func main() throws {
        checkDelayedReadAfterFastTurn()
        let requestValue: [String: Any] = [
            "id": 42, "method": "tool/requestUserInput", "completed": false,
            "params": ["appContext": ["large": "ignored"], "prompt": "ignored",
                       "questions": [["options": [["label": "Allow"], ["label": "Deny"]]]]]
        ]
        let state: [String: Any] = [
            "title": "한글 \"제목\" 😀", "updatedAt": 123, "hasUnreadTurn": true,
            "threadRuntimeStatus": ["type": "active", "activeFlags": ["waitingOnApproval"]],
            "turnHistory": ["history": ["entitiesByKey": ["t": [
                "turnId": "turn-1", "status": "completed", "turnStartedAtMs": 123,
                "items": [["text": "must not survive projection"]]
            ]]]],
            "requests": [requestValue],
            "messages": [["text": "ignored"]]
        ]
        let original: [String: Any] = ["type": "broadcast", "method": "thread-stream-state-changed",
            "version": 11, "sourceClientId": "owner", "params": ["hostId": "local", "conversationId": "thread",
            "change": ["type": "snapshot", "revision": 5, "conversationState": state]]]
        let parsed = try ActivityIPCDecoder.decode(JSONSerialization.data(withJSONObject: original))
        try checkMonitorVersions(original)
        try checkTurnTransitions()
        checkRequestTurnScope()
        checkSameSecondReadOrder()
        try checkAPIKeySession()
        checkHistoryTurnBatch()
        let params = parsed["params"] as! [String: Any]
        let change = params["change"] as! [String: Any]
        let projected = change["conversationState"] as! [String: Any]
        precondition(projected["title"] as? String == state["title"] as? String)
        precondition(projected["updatedAt"] as? Double == 123)
        precondition(projected["hasUnreadTurn"] as? Bool == true)
        precondition(projected["messages"] == nil)
        let history = (projected["turnHistory"] as! [String: Any])["history"] as! [String: Any]
        let turn = (history["entitiesByKey"] as! [String: Any])["t"] as! [String: Any]
        precondition(turn["turnId"] as? String == "turn-1" && turn["items"] == nil)
        let request = (projected["requests"] as! [[String: Any]])[0]
        precondition(request["id"] as? Int == 42 && request["completed"] as? Bool == false)
        let requestParams = request["params"] as! [String: Any]
        precondition(requestParams["appContext"] is NSNull)
        precondition(requestParams["prompt"] == nil)
        precondition((requestParams["questions"] as? [[String: Any]])?.count == 1)

        let patches: [[String: Any]] = [
            ["op": "replace", "path": ["title"], "value": "new"],
            ["op": "replace", "path": ["hasUnreadTurn"], "value": false],
            ["op": "replace", "path": ["threadRuntimeStatus", "activeFlags"], "value": ["waitingOnApproval"]],
            ["op": "replace", "path": ["turnHistory", "history", "entitiesByKey", "t", "status"], "value": "completed"],
            ["op": "replace", "path": ["requests"], "value": [requestValue]],
            ["op": "add", "path": ["requests", 0] as [Any], "value": requestValue],
            ["type": "replace", "path": ["requests", "0"], "value": requestValue],
            ["op": "replace", "path": ["requests", 0, "completed"] as [Any], "value": true],
            ["op": "remove", "path": ["requests", 0] as [Any]],
            ["op": "replace", "path": ["requests", 0, "params", "prompt"] as [Any], "value": "ignored"],
            ["op": "replace", "path": ["messages", 0, "text"] as [Any], "value": "large ignored text"]
        ]
        let patchMessage: [String: Any] = ["params": ["change": ["type": "patches", "baseRevision": 5,
                                                                "revision": 6, "patches": patches]]]
        let decoded = try ActivityIPCDecoder.decode(JSONSerialization.data(withJSONObject: patchMessage))
        let patchChange = (decoded["params"] as! [String: Any])["change"] as! [String: Any]
        let results = patchChange["patches"] as! [[String: Any]]
        precondition(results[0]["value"] as? String == "new")
        precondition(results[1]["value"] as? Bool == false)
        precondition(results[2]["value"] as? [String] == ["waitingOnApproval"])
        precondition(results[3]["value"] as? String == "completed")
        precondition(results[4]["value"] as? [NSDictionary] == [request as NSDictionary])
        precondition(results[5]["value"] as? NSDictionary == request as NSDictionary)
        precondition(results[6]["value"] as? NSDictionary == request as NSDictionary)
        precondition(results[7]["value"] as? Bool == true)
        precondition(results[8]["value"] == nil && results[8]["op"] as? String == "remove")
        precondition(results[9]["value"] == nil && results[9]["path"] != nil)
        precondition(results[10]["value"] == nil)
        let initialized = try ActivityIPCDecoder.decode(Data("{\"type\":\"response\",\"method\":\"initialize\",\"result\":{\"clientId\":\"client\"}}".utf8))
        precondition((initialized["result"] as? [String: Any])?["clientId"] as? String == "client")
        do {
            _ = try ActivityIPCDecoder.decode(Data("{invalid".utf8))
            preconditionFailure("Malformed IPC must be rejected")
        } catch {}
        print("PASS: projected snapshot, numeric bridging, approval metadata, patches and malformed IPC")
        if CommandLine.arguments.contains("--stress") { try stress() }
    }

    private static func checkMonitorVersions(_ original: [String: Any]) throws {
        let id = UUID().uuidString
        let snapshotRequest = PendingThreadRequest(identity: "tool/requestUserInput:42", kind: .appApproval, turnID: "turn-1")
        let addedRequestMethod = "item/commandExecution/requestApproval"
        let addedRequest = PendingThreadRequest(identity: "\(addedRequestMethod):command-1", kind: .approval, turnID: "turn-1")
        for version in [11, 13] {
            let monitor = ThreadActivityMonitor { _, _ in }
            var message = original
            message["version"] = version
            var params = message["params"] as! [String: Any]
            params["conversationId"] = id
            var change = params["change"] as! [String: Any]
            var state = change["conversationState"] as! [String: Any]
            state["threadRuntimeStatus"] = ["type": "active", "activeFlags": []] as [String: Any]
            state["turns"] = [["text": "unprojected v13 history"]]
            change["conversationState"] = state
            params["change"] = change
            message["params"] = params
            func receive() throws -> ThreadActivity? {
                let decoded = try ActivityIPCDecoder.decode(JSONSerialization.data(withJSONObject: message))
                return try monitor.testHookReceive(decoded, following: id)
            }
            func receivePatches(baseRevision: Int, _ patches: [[String: Any]]) throws -> ThreadActivity? {
                params["change"] = ["type": "patches", "baseRevision": baseRevision,
                                    "revision": baseRevision + 1, "patches": patches]
                message["params"] = params
                return try receive()
            }
            let active = try receive()
            precondition(active?.isRunning == true && active?.latestTurn?.id == "turn-1",
                         "Supported snapshots must reach the monitor, not just the decoder")
            precondition(active?.pendingRequests == [snapshotRequest])

            let added = try receivePatches(baseRevision: 5, [
                ["op": "add", "path": ["requests", 0] as [Any],
                 "value": ["id": "command-1", "method": addedRequestMethod, "completed": false] as [String: Any]]
            ])
            precondition(added?.pendingRequests == [snapshotRequest, addedRequest],
                         "v\(version) indexed add must update pending requests immediately")

            let requestCompleted = try receivePatches(baseRevision: 6, [
                ["op": "replace", "path": ["requests", 0, "completed"] as [Any], "value": true]
            ])
            precondition(requestCompleted?.pendingRequests == [snapshotRequest],
                         "v\(version) completed replacement must update pending requests immediately")

            let removed = try receivePatches(baseRevision: 7, [
                ["op": "remove", "path": ["requests", 1] as [Any]]
            ])
            precondition(removed?.pendingRequests.isEmpty == true,
                         "v\(version) indexed remove must update pending requests immediately")

            let completed = try receivePatches(baseRevision: 8, [
                ["op": "replace", "path": ["threadRuntimeStatus", "type"], "value": "idle"],
                ["op": "replace", "path": ["hasUnreadTurn"], "value": true]
            ])
            precondition(completed?.isRunning == false && completed?.isVisible == true)
            let read = try receivePatches(baseRevision: 9, [
                ["op": "replace", "path": ["hasUnreadTurn"], "value": false]
            ])
            precondition(read?.isVisible == false)
        }
        for version: Int? in [nil, 12, 14] {
            let monitor = ThreadActivityMonitor { _, _ in }
            var message = original
            message["version"] = version
            do {
                _ = try monitor.testHookReceive(message, following: "thread")
                preconditionFailure("Unverified or absent state protocol versions must still be rejected")
            } catch { }
        }
        print("PASS: v11/v13 monitor snapshots, indexed request patches, active-to-idle patches, read cleanup and unknown-version rejection")
    }

    private static func checkTurnTransitions() throws {
        let id = UUID().uuidString
        var receipts = ThreadActivityReadReceipts()
        let cleanup = ThreadNotificationReadCleanup(fetch: { $0([]) }, remove: { _ in })
        var menu: [ThreadActivity] = []
        var readTurns: [String] = [], completions: [String] = [], requests: [String] = []
        let monitor = ThreadActivityMonitor { rows, _ in menu = receipts.visibleRows(rows) }
        monitor.onRead = {
            readTurns.append($0.latestTurn!.id)
            receipts.acknowledgeExternally($0)
            cleanup.read($0)
        }
        monitor.onCompletion = {
            receipts.markCompleted($0)
            let content = UNMutableNotificationContent()
            content.userInfo = ["notificationScope": ThreadNotificationPreferences.scope(for: $0)!]
            let notification = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            precondition(!cleanup.wasRead(notification), "An idle runtime must not acknowledge an unfinished turn")
            completions.append($0.latestTurn!.id)
        }
        monitor.onAttention = { requests.append($0.requestIdentity!) }
        @discardableResult
        func receive(_ method: String, _ params: [String: Any], owner: String = "owner") throws -> ThreadActivity? {
            var params = params
            params["hostId"] = "local"
            params["conversationId"] = id
            let frame: [String: Any] = ["type": "broadcast", "method": method, "sourceClientId": owner,
                "version": method == "thread-read-state-changed" ? 3 : 13, "params": params]
            let decoded = try ActivityIPCDecoder.decode(JSONSerialization.data(withJSONObject: frame))
            let activity = try monitor.testHookReceive(decoded, following: id)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            return activity
        }
        let stream = "thread-stream-state-changed"
        let approval: [String: Any] = ["id": 1, "method": "item/commandExecution/requestApproval"]
        @discardableResult
        func patch(_ base: Int, _ patches: [[String: Any]], owner: String = "owner") throws -> ThreadActivity? {
            try receive(stream, ["change": ["type": "patches", "baseRevision": base, "revision": base + 1,
                "patches": patches] as [String: Any]], owner: owner)
        }
        @discardableResult
        func snapshot(_ revision: Int, _ turn: String, _ runtime: String, _ status: String,
                      unread: Bool, requests: [[String: Any]] = [], owner: String = "owner") throws -> ThreadActivity? {
            let state: [String: Any] = ["threadRuntimeStatus": ["type": runtime], "updatedAt": revision,
                "hasUnreadTurn": unread, "requests": requests, "turnHistory": ["history": [
                    "entitiesByKey": ["k": ["turnId": turn, "status": status, "turnStartedAtMs": 1] as [String: Any]]]]]
            return try receive(stream, ["change": ["type": "snapshot", "revision": revision,
                "conversationState": state] as [String: Any]], owner: owner)
        }

        try snapshot(1, "A", "active", "inProgress", unread: false)
        let partial = try snapshot(2, "A", "idle", "inProgress", unread: false)!
        // Opening the menu row has the same read-cleanup path as an external read.
        receipts.acknowledge(partial)
        cleanup.read(partial)
        let readPatch: [String: Any] = ["op": "replace", "path": ["hasUnreadTurn"], "value": false]
        try patch(2, [readPatch])
        try receive("thread-read-state-changed", ["hasUnreadTurn": false])
        precondition(readTurns.isEmpty && completions.isEmpty && partial.isRunning)
        try snapshot(4, "A", "idle", "completed", unread: true)
        precondition(completions == ["A"] && menu.map { $0.latestTurn?.id } == ["A"])
        try receive("thread-read-state-changed", ["hasUnreadTurn": false])
        precondition(readTurns == ["A"] && menu.isEmpty)

        let first = try snapshot(5, "B", "active", "inProgress", unread: false, requests: [approval])!
        let firstID = first.pendingRequests.first!.identity
        precondition(requests == [firstID])
        monitor.testHookDisconnected()
        try snapshot(1, "B", "active", "inProgress", unread: false, requests: [approval], owner: "next-owner")
        precondition(requests == [firstID], "A reconnect and owner change within a turn must not repeat the request")
        let patches: [[String: Any]] = [
            ["op": "replace", "path": ["requests"], "value": [approval]],
            ["op": "replace", "path": ["turnHistory", "history", "entitiesByKey", "k"],
             "value": ["turnId": "C", "status": "inProgress", "turnStartedAtMs": 2] as [String: Any]]
        ]
        let next = try patch(1, patches, owner: "next-owner")!
        let nextID = next.pendingRequests.first!.identity
        precondition(nextID != firstID && requests == [firstID, nextID],
                     "A reused RPC ID in the next turn must be distinct in the event and published row")
        try snapshot(3, "C", "active", "inProgress", unread: false, requests: [approval], owner: "next-owner")
        precondition(requests == [firstID, nextID])
        let turnOnly = try patch(3, [
            ["op": "replace", "path": ["turnHistory", "history", "entitiesByKey", "k"],
             "value": ["turnId": "D", "status": "inProgress", "turnStartedAtMs": 3] as [String: Any]]
        ], owner: "next-owner")!
        precondition(turnOnly.latestTurn?.id == "D" && turnOnly.pendingRequests.first?.identity == nextID)
        precondition(requests == [firstID, nextID], "Moving the turn alone must not reannounce an old request slot")
        let terminal = try patch(4, [
            ["op": "replace", "path": ["threadRuntimeStatus", "type"], "value": "idle"],
            ["op": "replace", "path": ["turnHistory", "history", "entitiesByKey", "k", "status"], "value": "completed"],
            ["op": "replace", "path": ["hasUnreadTurn"], "value": true]
        ], owner: "next-owner")!
        precondition(!terminal.isRunning && !terminal.isWaitingForApproval && completions == ["A", "D"],
                     "An untouched request from C cannot suppress completion of D")
        _ = try patch(5, [["op": "remove", "path": ["requests", 0] as [Any]]], owner: "next-owner")
        precondition(completions == ["A", "D"] && requests == [firstID, nextID])
        try snapshot(1, "B", "active", "inProgress", unread: false, requests: [approval], owner: "reconnected")
        precondition(requests == [firstID, nextID], "Replaying a previously notified turn must remain silent")
        print("PASS: split turn/read frames, menu and notification receipts, per-turn request IDs and reconnect dedupe")
    }

    private static func checkRequestTurnScope() {
        for kind in [ThreadAttentionKind.approval, .appApproval, .mcp, .answer] {
            for owner: String? in ["prior", "current", nil] {
                let request = PendingThreadRequest(identity: "rpc", kind: kind, turnID: owner)
                var task = ThreadActivity(id: "chat", title: "Test", runtime: "active", pendingRequests: [request],
                    latestTurn: ThreadTurnState(key: "t", id: "current", status: "inProgress"), unread: false, updatedAt: 1)
                var tracker = CompletionTracker()
                precondition(tracker.update([task], connected: true).isEmpty)
                task.runtime = "idle"
                task.latestTurn?.status = "completed"
                task.unread = true
                let pending = owner != "prior"
                precondition(task.isRunning == pending && task.isWaitingForApproval == (kind.isApproval && pending))
                precondition(tracker.update([task], connected: true).count == (pending ? 0 : 1))
                task.pendingRequests.removeAll()
                precondition(tracker.update([task], connected: true).count == (pending ? 1 : 0))
                precondition(tracker.update([task], connected: true).isEmpty)
            }
        }
    }

    private static func checkSameSecondReadOrder() {
        func task(_ turn: String, _ status: String) -> ThreadActivity {
            ThreadActivity(id: "chat", title: "Test", runtime: status == "inProgress" ? "active" : "idle",
                latestTurn: ThreadTurnState(key: turn, id: turn, status: status, startedAtMs: 1000),
                unread: status == "completed", updatedAt: 1)
        }
        let first = task("A", "completed"), next = task("B", "interrupted")
        var receipts = ThreadActivityReadReceipts()
        receipts.markCompleted(first)
        receipts.acknowledgeExternally(next)
        precondition(receipts.visibleRows([]).count == 1, "Equal timestamps alone cannot prove read order")
        for delayed in [false, true] {
            var tracked = ThreadActivityReadReceipts()
            let monitor = ThreadActivityMonitor { _, _ in }
            var completions = [String](), reads = [String]()
            monitor.onCompletion = { completions.append($0.latestTurn!.id); tracked.markCompleted($0) }
            monitor.onRead = { reads.append($0.latestTurn!.id); tracked.acknowledgeExternally($0) }
            monitor.testHookHistorySnapshot(.init(activities: [task("A", "inProgress")], readIDs: [], archivedIDs: []))
            let batch = CodexHistoryActivity.Snapshot(activities: [next], readIDs: delayed ? [] : ["chat"],
                                                     archivedIDs: [], previousTurns: [first])
            monitor.testHookHistorySnapshot(batch)
            if delayed {
                monitor.testHookHistorySnapshot(.init(activities: [next], readIDs: [], archivedIDs: []))
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                precondition(reads.isEmpty && tracked.visibleRows([]).count == 1)
            }
            let read = CodexHistoryActivity.Snapshot(activities: [next], readIDs: ["chat"], archivedIDs: [])
            monitor.testHookHistorySnapshot(read)
            monitor.testHookHistorySnapshot(read)
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            precondition(completions == ["A"] && reads == ["B"] && tracked.visibleRows([]).isEmpty,
                         "An ordered read after an interrupted turn retires the earlier pinned completion exactly once")
        }
    }

    private static func checkAPIKeySession() throws {
        let suite = "PlusCodex.ActivityIPCChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let startMs = now.timeIntervalSince1970 * 1000
        var published = [String](), approvals = [String](), completions = [String]()
        let monitor = ThreadActivityMonitor(defaults: defaults, eventClock: { now }) { rows, _ in
            published.append(contentsOf: rows.map { $0.latestTurn!.id })
        }
        monitor.onAttention = { event in
            precondition(event.kind == .approval && event.requestIdentity != nil)
            approvals.append(event.activity.latestTurn!.id)
        }
        monitor.onCompletion = { completions.append($0.latestTurn!.id) }
        monitor.selectAccount("local-api-session", principal: .apiKey)
        monitor.testHookDisconnected()
        now = now.addingTimeInterval(10)

        let id = UUID().uuidString
        let approval: [String: Any] = ["id": 1, "method": "item/commandExecution/requestApproval"]
        var revision = 0
        func sendTurn(_ turnID: String, startedAtMs: Double?, visible: Bool = true) throws {
            for completed in [false, true] {
                revision += 1
                var turn: [String: Any] = ["turnId": turnID, "status": completed ? "completed" : "inProgress"]
                if let startedAtMs { turn["turnStartedAtMs"] = startedAtMs }
                let state: [String: Any] = [
                    "threadRuntimeStatus": ["type": completed ? "idle" : "active"],
                    "title": "Private title", "updatedAt": now.timeIntervalSince1970, "hasUnreadTurn": completed,
                    "requests": completed ? [] : [approval],
                    "turnHistory": ["history": ["entitiesByKey": ["k": turn]]]
                ]
                let change: [String: Any] = ["type": "snapshot", "revision": revision, "conversationState": state]
                let frame: [String: Any] = ["type": "broadcast", "method": "thread-stream-state-changed",
                    "version": 13, "sourceClientId": "owner",
                    "params": ["hostId": "local", "conversationId": id, "change": change] as [String: Any]]
                let decoded = try ActivityIPCDecoder.decode(JSONSerialization.data(withJSONObject: frame))
                let row = try monitor.testHookReceive(decoded, following: id)
                if visible {
                    precondition(row?.latestTurn?.id == turnID && row?.isVisible == true)
                    precondition(row?.isRunning == !completed && row?.isWaitingForApproval == !completed)
                    if turnID == "chatgpt" {
                        precondition(row?.title == "Private title" && row?.apiKeyScope == nil)
                    } else {
                        precondition(row?.title == L10n.text("Codex 채팅") && row?.apiKeyScope != nil)
                        var other = row!
                        other.apiKeyScope = "unrelated"
                        let prefs = ThreadNotificationPreferences(defaults: defaults)
                        prefs.setEnabled(false, for: row!)
                        precondition(!prefs.enabled(row!) && prefs.enabled(other))
                        other.apiKeyScope = nil
                        precondition(prefs.enabled(other))
                    }
                } else {
                    precondition(row == nil, "A recent update must not expose an unverified API key turn")
                }
            }
        }

        try sendTurn("previous", startedAtMs: startMs - 1, visible: false)
        try sendTurn("undated", startedAtMs: nil, visible: false)
        try sendTurn("future", startedAtMs: startMs + 60_000, visible: false)
        try sendTurn("current", startedAtMs: startMs)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(Set(published) == ["current"] && approvals == ["current"] && completions == ["current"],
                     "Only the current API key turn may publish and notify once")

        // Switch before the main run loop delivers the queued API key rows and events.
        published.removeAll()
        try sendTurn("queued", startedAtMs: startMs + 1000)
        monitor.onValidateCodexLogin = { [weak monitor] in
            monitor?.onValidateCodexLogin = nil
            monitor?.selectAccount("chat@example.invalid", principal: .chatGPT(userID: "user", accountID: "workspace"))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(published.isEmpty && approvals == ["current"] && completions == approvals)
        monitor.testHookDisconnected()
        try sendTurn("chatgpt", startedAtMs: now.timeIntervalSince1970 * 1000)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(Set(published) == ["chatgpt"] && approvals == ["current", "chatgpt"] && completions == approvals,
                     "Queued API key callbacks must not reach the next login or suppress its events")
        print("PASS: API key session boundary, approval and completion events, and login switch isolation")
    }

    private static func checkHistoryTurnBatch() {
        func row(_ thread: String, _ turn: String, running: Bool = false, unread: Bool = false) -> ThreadActivity {
            ThreadActivity(id: thread, title: thread, runtime: running ? "active" : "idle",
                latestTurn: ThreadTurnState(key: turn, id: turn, status: running ? "inProgress" : "completed",
                                            startedAtMs: 1000), unread: unread, updatedAt: 1)
        }
        for readTurn in ["A", "B"] {
            var callbacks: [String] = [], updates: [[String]] = []
            var receipts = ThreadActivityReadReceipts()
            let monitor = ThreadActivityMonitor { rows, _ in
                updates.append(receipts.visibleRows(rows).compactMap { $0.latestTurn?.id }.sorted())
            }
            monitor.onCompletion = {
                callbacks.append("done-\($0.id)-\($0.latestTurn!.id)")
                receipts.markCompleted($0)
            }
            monitor.onRead = {
                callbacks.append("read-\($0.id)-\($0.latestTurn!.id)")
                receipts.acknowledgeExternally($0)
            }
            let other = row("other", "B", unread: true)
            func apply(_ snapshot: CodexHistoryActivity.Snapshot) {
                monitor.testHookHistorySnapshot(snapshot)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            apply(.init(activities: [row("chat", "A", running: true), other], readIDs: [], archivedIDs: []))
            precondition(callbacks.isEmpty)
            updates.removeAll()
            let finalRead = readTurn == "B"
            let batch = CodexHistoryActivity.Snapshot(
                activities: [row("chat", "C"), other],
                readIDs: finalRead ? ["chat"] : [], archivedIDs: [],
                previousTurns: [row("chat", "A", unread: readTurn != "A"), row("chat", "B", unread: readTurn != "B")],
                previousReadTurnIDs: ["chat": readTurn])
            apply(batch)
            apply(batch)
            var expected: [String] = []
            for turn in ["A", "B", "C"] {
                expected.append("done-chat-" + turn)
                if turn == readTurn || (turn == "C" && finalRead) { expected.append("read-chat-" + turn) }
            }
            precondition(callbacks == expected, "Expected \(expected), got \(callbacks)")
            precondition(updates == [finalRead ? ["B"] : ["B", "C"]],
                         "Only the final snapshot may update the menu. Received \(updates)")
        }
        print("PASS: history A/B/C completion order, exact previous and final reads, unrelated chat and replay isolation, one UI update")
    }

    private static func footprint(peak: Bool = false) -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return peak ? UInt64(info.ledger_phys_footprint_peak) : info.phys_footprint
    }

    private static func stress() throws {
        let item = "{\"text\":\"" + String(repeating: "tool output ", count: 64) + "\",\"type\":\"text\",\"index\":1}"
        let data = autoreleasepool {
            Data(("{\"params\":{\"change\":{\"conversationState\":{\"title\":\"test\",\"messages\":[" +
                  Array(repeating: item, count: 32768).joined(separator: ",") + "]}}}}").utf8)
        }
        let legacy = CommandLine.arguments.contains("--legacy")
        print("mode=\(legacy ? "full" : "projected") bytes=\(data.count) baseline=\(footprint())")
        for index in 1...12 {
            try autoreleasepool {
                let value = legacy ? try JSONSerialization.jsonObject(with: data) as! [String: Any]
                    : try ActivityIPCDecoder.decode(data)
                // Exercise the same dictionary bridges as ThreadActivityMonitor,
                // not just the lazily decoded top-level Foundation object.
                let params = value["params"] as! [String: Any]
                let change = params["change"] as! [String: Any]
                let state = change["conversationState"] as! [String: Any]
                precondition(state["title"] as? String == "test")
                print("iteration=\(index) during=\(footprint())")
                withExtendedLifetime(value) {}
            }
            print("iteration=\(index) after=\(footprint()) peak=\(footprint(peak: true))")
        }
    }
}
