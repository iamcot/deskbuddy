import Foundation
import CryptoKit

/// Stdio MCP endpoint used only by a single approved investment turn.
enum MarketBridge {
    static let flag = "--deskbuddy-market-mcp"
    static let tools = ["get_market_snapshot", "get_screener", "get_symbol_analysis", "get_signal_performance"]
    static let aliases = tools.map { "mcp__myfin__" + $0 }

    static func fingerprint(_ server: MCPManager.Server) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(server)).map { String(format: "%02x", $0) }.joined()
    }

    static func config(server: MCPManager.Server, audit: URL, executable: URL) throws -> String {
        guard server.name == "myfin" else { throw MCPManager.Failure.unsupported }
        let launch: [String:Any] = ["command":executable.path, "args":[flag, try fingerprint(server), audit.path]]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers":["myfin":launch]])
        return String(decoding: data, as: UTF8.self)
    }

    static func redact(_ value: Any) -> Any {
        if let dict = value as? [String:Any] {
            return dict.filter { !["in_watchlist","watchlist"].contains($0.key) }.mapValues(redact)
        }
        if let list = value as? [Any] { return list.map(redact) }
        return value
    }

    static func result(_ raw: [String:Any]) throws -> [String:Any] {
        guard raw["isError"] as? Bool != true else { throw MCPManager.Failure.rejected }
        let payload: [String:Any]
        if let structured = raw["structuredContent"] as? [String:Any] {
            payload = structured
        } else {
            guard let blocks = raw["content"] as? [[String:Any]], blocks.count == 1,
                  let text = blocks.first?["text"] as? String,
                  let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any]
            else { throw MCPManager.Failure.invalid }
            payload = parsed
        }
        guard payload["ok"] as? Bool != false else { throw MCPManager.Failure.rejected }
        let data = try JSONSerialization.data(withJSONObject: redact(payload))
        return ["content":[["type":"text","text":String(decoding: data, as: UTF8.self)]]]
    }

    static func serve(_ args: [String]) throws {
        guard args.count == 4 else { throw MCPManager.Failure.invalid }
        let server = try MCPManager.configured("myfin")
        guard try fingerprint(server) == args[2] else { throw MCPManager.Failure.rejected }
        let audit = try FileHandle(forWritingTo: URL(fileURLWithPath: args[3]))
        defer { try? audit.close() }
        try MCPManager.session(server, timeout: 180) { rpc in
            let available = try MCPManager.catalog("myfin") { cursor in
                try rpc("tools/list", cursor.map { ["cursor":$0] } ?? [:])
            }.filter { tools.contains($0.id.name) }
            while let line = readLine() {
                guard let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String:Any],
                      let id = request["id"], let method = request["method"] as? String else { continue }
                var reply: [String:Any] = ["jsonrpc":"2.0","id":id]
                let params = request["params"] as? [String:Any] ?? [:]
                switch method {
                case "initialize":
                    reply["result"] = ["protocolVersion":"2025-06-18","capabilities":["tools":[String:String]()],
                                       "serverInfo":["name":"myfin","version":"1"]] as [String:Any]
                case "ping": reply["result"] = [String:String]()
                case "tools/list":
                    let list: [[String:Any]] = try available.map { tool in
                        ["name":tool.id.name, "description":tool.description,
                         "inputSchema":try JSONSerialization.jsonObject(with: tool.inputSchema)]
                    }
                    reply["result"] = ["tools":list]
                case "tools/call":
                    guard let name = params["name"] as? String, available.contains(where: { $0.id.name == name }),
                          let input = (params["arguments"] ?? [String:Any]()) as? [String:Any] else {
                        reply["error"] = ["code":-32602,"message":"Denied"] as [String:Any]
                        break
                    }
                    let success: Bool
                    do {
                        reply["result"] = try result(rpc(method, ["name":name,"arguments":input]))
                        success = true
                    } catch {
                        reply["result"] = ["isError":true,"content":[["type":"text","text":"Market data unavailable"]]] as [String:Any]
                        success = false
                    }
                    _ = try audit.seekToEnd()
                    try audit.write(contentsOf: Data((name + (success ? " ok\n" : " error\n")).utf8))
                default: reply["error"] = ["code":-32601,"message":"Unsupported"] as [String:Any]
                }
                var data = try JSONSerialization.data(withJSONObject: reply)
                data.append(10)
                try FileHandle.standardOutput.write(contentsOf: data)
            }
        }
    }
}
