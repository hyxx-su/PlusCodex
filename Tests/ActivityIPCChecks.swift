import Foundation
import Darwin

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
        let snapshotRequest = PendingThreadRequest(identity: "tool/requestUserInput:42", kind: .appApproval)
        let addedRequestMethod = "item/commandExecution/requestApproval"
        let addedRequest = PendingThreadRequest(identity: "\(addedRequestMethod):command-1", kind: .approval)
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
