import Foundation

/// One engine instance per session. Call from the main queue.
/// Claude takes a serialized user frame, Ollama takes plain text.
protocol EngineHost: AnyObject {
    func start() throws
    func send(_ input: String)
    func cancel()
    func stop()
}

/// Keep each process's partial UTF-8 and pending writes separate across restarts.
final class ClaudeHost: EngineHost, @unchecked Sendable {
    private let process: Process
    private let input = Pipe()
    private let io = DispatchQueue(label: "deskbuddy.claude.io", qos: .userInitiated)
    private var buffer = Data() // io only
    private var stopped = false // main queue only
    var onEvent: ((BrainEvent) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onWriteFailure: (() -> Void)?

    init(process: Process) { self.process = process }

    func start() throws {
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.io.async { self.ingest(data) }
        }
        process.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.onExit?(status)
            }
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: end)
            buffer.removeSubrange(...end)
            guard let event = try? JSONDecoder().decode(BrainEvent.self, from: line) else { continue }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.onEvent?(event)
            }
        }
    }

    func send(_ input: String) {
        guard !stopped, process.isRunning else { onWriteFailure?(); return }
        let handle = self.input.fileHandleForWriting
        io.async { [weak self] in
            do { try handle.write(contentsOf: Data((input + "\n").utf8)) }
            catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    self.onWriteFailure?()
                }
            }
        }
    }

    func cancel() {
        if process.isRunning { process.interrupt() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        let handle = input.fileHandleForWriting
        io.async { try? handle.close() }
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
