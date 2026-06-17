//
//  FramedConnection.swift
//  torchat-test
//
//  NWConnection-backed transport that speaks the 4-byte big-endian length
//  prefix framing shared by every TCP connection in school-tor.
//

import Foundation
import Network

enum FramedConnectionError: Error, LocalizedError {
    case connectionFailed(String)
    case closed
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let s): return "Connection failed: \(s)"
        case .closed: return "Connection closed"
        case .decodingFailed(let s): return "Decoding failed: \(s)"
        }
    }
}

/// Thin async wrapper around `NWConnection` that handles the wire-framing
/// shared by every component in school-tor: `[4-byte BE length][payload]`.
actor FramedConnection {
    private let connection: NWConnection
    private var isOpen = false

    init(host: String, port: UInt16) {
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port)!
        let params = NWParameters.tcp
        params.allowFastOpen = false
        self.connection = NWConnection(host: nwHost, port: nwPort, using: params)
    }

    /// Establish the underlying TCP connection. Throws on failure.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    continuation.resume()
                case .failed(let error):
                    continuation.resume(throwing: FramedConnectionError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    continuation.resume(throwing: FramedConnectionError.closed)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
        connection.stateUpdateHandler = nil
        isOpen = true
    }

    /// Cancel the underlying connection.
    func close() {
        guard isOpen else { return }
        isOpen = false
        connection.cancel()
    }

    /// Send raw bytes prefixed by their 4-byte big-endian length.
    func sendFramed(_ payload: Data) async throws {
        var framed = Data(capacity: 4 + payload.count)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
        framed.append(payload)
        try await sendRaw(framed)
    }

    /// Send raw bytes with no extra framing applied. (Used by `TorTransport`
    /// for re-framing onion blobs that already carry their own length prefix.)
    func sendRaw(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: FramedConnectionError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Receive exactly one framed message. Returns the inner payload (without
    /// the 4-byte length prefix). Throws ``FramedConnectionError/closed`` on EOF.
    func receiveFramed() async throws -> Data {
        let header = try await receiveExact(4)
        let length = header.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard length > 0 else { return Data() }
        return try await receiveExact(Int(length))
    }

    /// Receive exactly `count` bytes from the wire, looping over partial reads.
    private func receiveExact(_ count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunk = try await receiveSome(min: 1, max: remaining)
            if chunk.isEmpty { throw FramedConnectionError.closed }
            buffer.append(chunk)
        }
        return buffer
    }

    private func receiveSome(min: Int, max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: min, maximumLength: max) { content, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: FramedConnectionError.connectionFailed(error.localizedDescription))
                } else if let content {
                    continuation.resume(returning: content)
                } else if isComplete {
                    continuation.resume(throwing: FramedConnectionError.closed)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }
}
