#if canImport(Network)
import Foundation
import Network

/// An encrypted connection to a mail server.
public final class TLSConnection: MailConnection {
    private static let patience: TimeInterval = 30
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mail")

    public init(host: String) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: 993, using: .tls)
        connection.stateUpdateHandler = { [connection] state in
            // Without a network the connection waits forever, so give up and let the person try again.
            if case .waiting = state { connection.cancel() }
        }
        connection.start(queue: queue)
    }

    public func send(_ data: Data) async throws {
        try await withPatience {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                self.connection.send(content: data, completion: .contentProcessed { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                })
            }
        }
    }

    public func receive() async throws -> Data {
        try await withPatience {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
                self.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    if let data, !data.isEmpty { done.resume(returning: data) }
                    else { done.resume(throwing: error ?? MailError.closed) }
                }
            }
        }
    }

    public func close() async { connection.cancel() }

    /// Closes the connection when the server goes quiet or the scan is stopped, which ends whatever is waiting on it.
    private func withPatience<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        let timer = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + Self.patience, execute: timer)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler { try await work() } onCancel: { connection.cancel() }
    }
}
#endif
