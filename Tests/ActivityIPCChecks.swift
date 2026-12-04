import Foundation
import Darwin
import UserNotifications

@main
struct ActivityIPCChecks {
    static func main() throws {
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
        try snapshot(1, "B", "active", "inProgress", unread: false, requests: [approval], owner: "reconnected")
        precondition(requests == [firstID, nextID], "Replaying a previously notified turn must remain silent")
        print("PASS: split turn/read frames, menu and notification receipts, per-turn request IDs and reconnect dedupe")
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
