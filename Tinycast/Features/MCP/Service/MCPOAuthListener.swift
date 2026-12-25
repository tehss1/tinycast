import Foundation
import Network

@MainActor
final class MCPOAuthListener {
    nonisolated static let redirectURI = "http://127.0.0.1:4962/callback"
    private var task: Task<Void, Never>?
    private var ready: CheckedContinuation<Void, Error>?
    private var reply: CheckedContinuation<String, Error>?
    private var result: Result<String, Error>?
    private var accepted = false

    isolated deinit { task?.cancel() }

    func start(
        state: String, issuer: String, requiresIssuer: Bool, timeout: Duration = .seconds(300)
    ) async throws {
        guard result == nil else { throw CancellationError() }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: 4962)
        let listener = try NWListener(using: parameters)
        listener.newConnectionLimit = 16
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                ready = continuation
                task = Task { [weak self] in
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            group.addTask { [weak self] in
                                await self?.run(
                                    listener, state: state, issuer: issuer, requiresIssuer: requiresIssuer)
                            }
                            group.addTask {
                                try await Task.sleep(for: timeout)
                                throw MCPOAuth.Failure.timedOut
                            }
                            defer { group.cancelAll() }
                            _ = try await group.next()
                        }
                    } catch {
                        self?.finish(.failure(error))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func code() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { reply = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    /// Cancels, then returns once the listener has let go of its fixed port.
    func close() async {
        cancel()
        await task?.value
    }

    private func finish(_ result: Result<String, Error>) {
        guard self.result == nil else { return }
        self.result = result
        ready?.resume(throwing: result.failure ?? CancellationError())
        ready = nil
        reply?.resume(with: result)
        reply = nil
        task?.cancel()
    }

    /// Returns only once the port is free. `NetworkListener.run` returns while its socket is still
    /// closing and never reports `.cancelled`, so this uses `NWListener`, which reports it afterwards.
    private func run(
        _ listener: NWListener, state: String, issuer: String, requiresIssuer: Bool
    ) async {
        let (states, stateFeed) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { status in
            stateFeed.yield(status)
            if status == .cancelled { stateFeed.finish() }
        }
        let (connections, connectionFeed) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { connectionFeed.yield($0) }
        // Unstructured, so cancelling the sign-in does not stop it before `.cancelled` arrives.
        let released = Task { [weak self] in
            for await status in states { self?.listenerChanged(to: status) }
        }
        listener.start(queue: .main)
        await withDiscardingTaskGroup { group in
            for await connection in connections {
                group.addTask { [weak self] in
                    await self?.receive(
                        connection, state: state, issuer: issuer, requiresIssuer: requiresIssuer)
                }
            }
        }
        listener.cancel()
        await released.value
    }

    private func listenerChanged(to status: NWListener.State) {
        switch status {
        case .ready:
            ready?.resume()
            ready = nil
        case .waiting, .failed:
            finish(.failure(MCPOAuth.Failure.listenerUnavailable))
        default: break
        }
    }

    private func read(
        _ connection: NWConnection, state: String, issuer: String, requiresIssuer: Bool
    ) async throws {
        var bytes = Data()
        while bytes.count < 8192 {
            let message = try await connection.receive(atMost: 8192 - bytes.count)
            bytes.append(message.content)
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil { break }
            if message.endOfStream { return }
        }
        guard !accepted else { return }
        guard let request = String(bytes: bytes, encoding: .utf8), request.contains("\r\n\r\n") else {
            return
        }
        let line = request.components(separatedBy: "\r\n").first ?? ""
        let parts = line.split(separator: " ")
        var outcome: Result<String, Error>?
        if parts.count == 3, parts[0] == "GET" {
            do {
                let code = try MCPOAuth.callback(
                    String(parts[1]), state: state, issuer: issuer,
                    requiresIssuer: requiresIssuer)
                outcome = .success(code)
            } catch MCPOAuth.Failure.denied {
                outcome = .failure(MCPOAuth.Failure.denied)
            } catch { outcome = nil }
        }
        let status = outcome == nil ? "400 Bad Request" : "200 OK"
        let page =
            outcome == nil
            ? String(localized: "Invalid sign-in response.")
            : String(localized: "Return to Tinycast. You can close this tab.")
        let response =
            "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Cache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\n"
            + "Connection: close\r\nContent-Length: \(page.utf8.count)\r\n\r\n\(page)"
        if outcome != nil { self.accepted = true }
        do {
            try await connection.sendFinal(Data(response.utf8))
        } catch {
            if let outcome { self.finish(outcome) }
            throw error
        }
        if let outcome { self.finish(outcome) }
    }

    private func receive(
        _ connection: NWConnection, state: String, issuer: String, requiresIssuer: Bool
    ) async {
        connection.start(queue: .main)
        defer { connection.cancel() }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    try await self?.read(
                        connection, state: state, issuer: issuer, requiresIssuer: requiresIssuer)
                }
                group.addTask { try await Task.sleep(for: .seconds(5)) }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } catch { return }
    }
}

private extension Result where Success == String, Failure == Error {
    var failure: Error? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

private extension NWConnection {
    func receive(atMost limit: Int) async throws -> (content: Data, endOfStream: Bool) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receive(minimumIncompleteLength: 1, maximumLength: limit) { content, _, ended, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: (content ?? Data(), ended))
                    }
                }
            }
        } onCancel: {
            cancel()
        }
    }

    func sendFinal(_ content: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                send(
                    content: content, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    })
            }
        } onCancel: {
            cancel()
        }
    }
}
