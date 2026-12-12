import Foundation

/// One short-lived stdio session with the bundled server. No shell, extension or model-supplied binary.
enum LocalMCP {
    static func execute(_ call: LocalCall, allowed: [LocalSkill], approvedID: String?) async throws -> String {
        let skill = try call.validated(for: allowed)
        let definition = try SkillDefinition.load(skill.rawValue)
        guard definition.enabled(), definition.tools == [call.name] else { throw LocalCall.Problem.denied }
        guard skill != .reminder || approvedID == call.actionID else { throw LocalCall.Problem.denied }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            try run(call, skill: skill)
        }.value
    }

    private static func run(_ call: LocalCall, skill: LocalSkill) throws -> String {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/DeskBuddyMCP")
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["DESKBUDDY_LOCAL_ACTION"] = skill == .reminder ? call.actionID : nil
        process.environment = env
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        func rpc(_ method: String, id: Int?, params: [String: Any]) throws -> [String: Any] {
            var frame: [String: Any] = ["jsonrpc":"2.0", "method":method, "params":params]
            if let id { frame["id"] = id }
            var bytes = try JSONSerialization.data(withJSONObject: frame)
            bytes.append(10)
            try input.fileHandleForWriting.write(contentsOf: bytes)
            guard let id else { return [:] }
            var data = Data()
            while data.last != 10 {
                let more = output.fileHandleForReading.availableData
                guard !more.isEmpty, data.count + more.count <= 4_194_304 else { throw LocalCall.Problem.unavailable }
                data.append(more)
            }
            guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  response["id"] as? Int == id, response["error"] == nil,
                  let result = response["result"] as? [String: Any], result["isError"] as? Bool != true
            else { throw LocalCall.Problem.unavailable }
            return result
        }
        let hello = try rpc("initialize", id: 1, params: [
            "protocolVersion":"2024-11-05", "capabilities":[String:String](),
            "clientInfo":["name":"DeskBuddy","version":"1"]])
        guard hello["protocolVersion"] as? String == "2024-11-05" else { throw LocalCall.Problem.unavailable }
        _ = try rpc("notifications/initialized", id: nil, params: [:])
        let result = try rpc("tools/call", id: 2, params: ["name":call.name, "arguments":call.arguments])
        guard let content = result["content"] as? [[String: Any]], let text = content.first?["text"] as? String
        else { throw LocalCall.Problem.unavailable }
        return text
    }
}
