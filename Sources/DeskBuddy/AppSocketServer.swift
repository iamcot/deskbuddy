import Foundation
import Network
import os

// MARK: - AppSocketServer
// Unix domain socket tại ~/.deskbuddy/run/app.sock
// Token auth: đọc từ ~/.deskbuddy/run/token
// Protocol: newline-delimited JSON
// Request:  {"id":"uuid","token":"...","method":"teams.listChats","params":{...}}
// Response: {"id":"uuid","ok":true,"result":...} | {"id":"uuid","ok":false,"error":"..."}

final class AppSocketServer: @unchecked Sendable {
    static let shared = AppSocketServer()

    private let runDir: URL
    private let sockPath: String
    private let tokenPath: String
    private let token: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "vn.deskbuddy.socket", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "vn.deskbuddy.socket.client", qos: .userInitiated, attributes: .concurrent)
    // Mọi lệnh AX chạy trên MỘT serial queue dùng chung với MeetingMonitor/CaptionReader.
    var axQueue: DispatchQueue { AXService.shared.queue }

    // Dispatcher: method name → handler
    private var handlers: [String: @Sendable ([String: Any]) throws -> Any] = [:]
    // Handler không đụng AX, được phép chờ lâu (vd hỏi quyền user): chạy ngoài axQueue.
    private var waitingHandlers: [String: (timeout: TimeInterval, fn: @Sendable ([String: Any]) throws -> Any)] = [:]
    private let waitQueue = DispatchQueue(label: "vn.deskbuddy.socket.wait", qos: .userInitiated, attributes: .concurrent)

    private init() {
        runDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/run")
        sockPath = runDir.appendingPathComponent("app.sock").path
        tokenPath = runDir.appendingPathComponent("token").path
        token = Self.generateToken()
    }

    // MARK: - Start / Stop

    func start() {
        prepareRunDir()
        writeToken()
        startListener()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        try? FileManager.default.removeItem(atPath: sockPath)
    }

    // MARK: - Register handlers

    func register(_ method: String, deadline: TimeInterval = 8, handler: @escaping @Sendable ([String: Any]) throws -> Any) {
        handlers[method] = handler
        if deadline != 8 { axDeadlines[method] = deadline }
    }
    private var axDeadlines: [String: TimeInterval] = [:]

    /// Handler KHÔNG dùng AX, có thể chặn tới `timeout` giây (không giữ axQueue).
    func registerWaiting(_ method: String, timeout: TimeInterval,
                         handler: @escaping @Sendable ([String: Any]) throws -> Any) {
        waitingHandlers[method] = (timeout, handler)
    }

    // MARK: - Setup

    private func startListener() {
        queue.async { self.runBSDServer() }
    }

    private func prepareRunDir() {
        let fm = FileManager.default
        try? fm.createDirectory(at: runDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runDir.path)
        try? fm.removeItem(atPath: sockPath)
    }

    private func writeToken() {
        let data = Data(token.utf8)
        FileManager.default.createFile(atPath: tokenPath, contents: data)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenPath)
    }

    private func runBSDServer() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = sockPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            pathBytes.withUnsafeBytes { src in
                buf.copyMemory(from: UnsafeRawBufferPointer(start: src.baseAddress,
                                                            count: min(src.count, maxLen - 1)))
            }
        }

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { close(fd); return }
        chmod(sockPath, 0o600)
        guard listen(fd, 10) == 0 else { close(fd); return }

        while true {
            let clientFd = accept(fd, nil, nil)
            guard clientFd >= 0 else { continue }
            clientQueue.async { self.handleClient(clientFd) }
        }
    }

    // MARK: - Handle connection

    private func handleClient(_ fd: Int32) {
        defer { close(fd) }

        var tv = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buf = Data()
        var tmp = [UInt8](repeating: 0, count: 1024)
        while !buf.contains(UInt8(ascii: "\n")) {
            let n = read(fd, &tmp, tmp.count)
            guard n > 0 else { break }
            buf.append(contentsOf: tmp[..<n])
        }

        guard let line = buf.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first,
              let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let reqId = json["id"] as? String
        else {
            sendError(fd: fd, id: "?", message: "Invalid JSON")
            return
        }

        guard let reqToken = json["token"] as? String, reqToken == token else {
            sendError(fd: fd, id: reqId, message: "Unauthorized")
            return
        }

        guard let method = json["method"] as? String else {
            sendError(fd: fd, id: reqId, message: "Missing method")
            return
        }

        let handler: @Sendable ([String: Any]) throws -> Any
        let runQueue: DispatchQueue
        let deadline: TimeInterval
        if let h = handlers[method] {
            handler = h; runQueue = axQueue; deadline = axDeadlines[method] ?? 8
        } else if let w = waitingHandlers[method] {
            handler = w.fn; runQueue = waitQueue; deadline = w.timeout
        } else {
            DiagLog.write("socket", "unknown method \(method)")
            sendError(fd: fd, id: reqId, message: "Unknown method: \(method)")
            return
        }

        let request = Data(line)
        let started = Date()
        // Only encoded data crosses queues. A late handler cannot write to a reused socket.
        let sem = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: Optional<Result<Data, Error>>.none)
        runQueue.async {
            let outcome = Result<Data, Error> {
                let object = try JSONSerialization.jsonObject(with: request) as? [String: Any]
                let value = try handler(object?["params"] as? [String: Any] ?? [:])
                return try JSONSerialization.data(withJSONObject: ["id": reqId, "ok": true, "result": value])
            }
            result.withLock { $0 = outcome }
            sem.signal()
        }
        let timedOut = sem.wait(timeout: .now() + deadline) == .timedOut
        let ms = Int(Date().timeIntervalSince(started) * 1000)

        if timedOut {
            DiagLog.write("socket", "\(method) TIMEOUT after \(Int(deadline))s")
            sendError(fd: fd, id: reqId, message: "ax_timeout: \(method) quá \(Int(deadline))s")
            return
        }
        switch result.withLock({ $0 }) {
        case .success(let data):
            DiagLog.write("socket", "\(method) ok \(ms)ms")
            sendLine(fd: fd, data: data)
        case .failure(let err):
            DiagLog.write("socket", "\(method) ERROR \(ms)ms: \(err.localizedDescription)")
            sendError(fd: fd, id: reqId, message: err.localizedDescription)
        case nil:
            sendError(fd: fd, id: reqId, message: "No result")
        }
    }

    private func sendError(fd: Int32, id: String, message: String) {
        let obj: [String: Any] = ["id": id, "ok": false, "error": message]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        sendLine(fd: fd, data: data)
    }

    private func sendLine(fd: Int32, data: Data) {
        guard var line = String(data: data, encoding: .utf8)
        else { return }
        line += "\n"
        line.withCString { ptr in
            _ = write(fd, ptr, strlen(ptr))
        }
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
