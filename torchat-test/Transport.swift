//
//  Transport.swift
//  torchat-test
//
//  Abstracts the underlying transport (direct TCP or 3-hop Tor circuit) used
//  by ``ChatClient``. Both implementations expose the same async API:
//   - sendChat:    send one chat-protocol frame.
//   - receiveChat: await one chat-protocol frame (push, or response).
//   - close:       tear down.
//

import Foundation

protocol ChatTransport: Actor {
    nonisolated var isTor: Bool { get }
    func sendChat(type: String, data: [String: AnyCodable]) async throws
    /// Returns the next chat-protocol envelope (already JSON-decoded). Returns
    /// `nil` when the transport is closed cleanly.
    func receiveChat() async throws -> ChatEnvelope?
    func close()
}

// MARK: - Direct transport

/// Plain TCP to the chat server, no onion routing. Every send/recv goes over
/// the same persistent socket.
actor DirectTransport: ChatTransport {
    nonisolated let isTor = false
    private let connection: FramedConnection
    private var closed = false

    init(host: String, port: UInt16) async throws {
        self.connection = FramedConnection(host: host, port: port)
        try await connection.start()
    }

    func sendChat(type: String, data: [String: AnyCodable]) async throws {
        let json = try encodeEnvelope(type: type, data: data)
        try await connection.sendFramed(json)
    }

    func receiveChat() async throws -> ChatEnvelope? {
        do {
            let payload = try await connection.receiveFramed()
            return try JSONDecoder().decode(ChatEnvelope.self, from: payload)
        } catch FramedConnectionError.closed {
            return nil
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        Task { await connection.close() }
    }
}

// MARK: - Tor transport

/// Three-hop onion routing circuit. After construction the client sends
/// `RELAY`s on a single TCP socket to the entry node. Server-pushed messages
/// arrive via a background poll loop (empty RELAYs whose exit-side timeout
/// paces ~2/s).
actor TorTransport: ChatTransport {
    nonisolated let isTor = true

    private let connection: FramedConnection
    private let circuitID: String
    private let k1: Data
    private let k2: Data
    private let k3: Data

    private var inbox: [Result<ChatEnvelope, Error>] = []
    private var waiters: [(Result<ChatEnvelope?, Error>) -> Void] = []
    private var pollTask: Task<Void, Never>?
    private var closed = false

    /// Async lock serialising the full RELAY → RELAY_RESPONSE round-trip so
    /// the background poll loop and a user-initiated send cannot interleave
    /// on the shared circuit socket (matches the `threading.Lock` in the
    /// Python TorSocket).
    private var relayLocked = false
    private var relayWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        directoryHost: String,
        directoryPort: UInt16,
        chatHost: String,
        chatPort: UInt16
    ) async throws {
        let nodes = try await Self.fetchNodes(host: directoryHost, port: directoryPort)
        let (entry, middle, exit) = try Self.pickNodes(nodes)

        let cid = UUID().uuidString
        let k1 = SecureRandom.bytes(16)
        let k2 = SecureRandom.bytes(16)
        let k3 = SecureRandom.bytes(16)

        let exitPayload = try Self.makeSetupPayload(
            pubKey: exit.publicKey,
            inner: [
                "key": AnyCodable(k3.base64EncodedString()),
                "dest_host": AnyCodable(chatHost),
                "dest_port": AnyCodable(Int(chatPort))
            ]
        )
        let middlePayload = try Self.makeSetupPayload(
            pubKey: middle.publicKey,
            inner: [
                "key": AnyCodable(k2.base64EncodedString()),
                "next_host": AnyCodable(exit.host),
                "next_port": AnyCodable(exit.port),
                "forward_payload": AnyCodable(exitPayload)
            ]
        )
        let entryPayload = try Self.makeSetupPayload(
            pubKey: entry.publicKey,
            inner: [
                "key": AnyCodable(k1.base64EncodedString()),
                "next_host": AnyCodable(middle.host),
                "next_port": AnyCodable(middle.port),
                "forward_payload": AnyCodable(middlePayload)
            ]
        )

        let conn = FramedConnection(host: entry.host, port: UInt16(entry.port))
        try await conn.start()

        let setup: [String: AnyCodable] = [
            "type": AnyCodable("CIRCUIT_SETUP"),
            "circuit_id": AnyCodable(cid),
            "payload": AnyCodable(entryPayload)
        ]
        let setupData = try JSONSerialization.data(
            withJSONObject: AnyCodableHelpers.toJSONObject(setup),
            options: []
        )
        try await conn.sendFramed(setupData)

        let respBytes = try await conn.receiveFramed()
        guard
            let respObj = try JSONSerialization.jsonObject(with: respBytes) as? [String: Any],
            let status = respObj["status"] as? String, status == "ok"
        else {
            await conn.close()
            let preview = String(data: respBytes, encoding: .utf8) ?? "?"
            throw FramedConnectionError.decodingFailed("Circuit setup rejected: \(preview)")
        }

        self.connection = conn
        self.circuitID = cid
        self.k1 = k1
        self.k2 = k2
        self.k3 = k3

        startPollLoop()
    }

    // MARK: Directory lookup

    private static func fetchNodes(host: String, port: UInt16) async throws -> [String: [DirectoryNode]] {
        let conn = FramedConnection(host: host, port: port)
        try await conn.start()
        defer { Task { await conn.close() } }

        let req: [String: AnyCodable] = ["type": AnyCodable("GET_NODES")]
        let reqData = try JSONSerialization.data(
            withJSONObject: AnyCodableHelpers.toJSONObject(req),
            options: []
        )
        try await conn.sendFramed(reqData)

        let raw = try await conn.receiveFramed()
        let decoded = try JSONDecoder().decode(DirectoryResponse.self, from: raw)
        return decoded.nodes
    }

    private static func pickNodes(
        _ nodes: [String: [DirectoryNode]]
    ) throws -> (entry: DirectoryNode, middle: DirectoryNode, exit: DirectoryNode) {
        let missing = ["entry", "middle", "exit"].filter { (nodes[$0] ?? []).isEmpty }
        guard missing.isEmpty else {
            let noun = missing.count > 1 ? "nodes" : "node"
            throw FramedConnectionError.decodingFailed(
                "No \(missing.joined(separator: ", ")) \(noun) available"
            )
        }
        guard
            let entry = nodes["entry"]?.randomElement(),
            let middle = nodes["middle"]?.randomElement(),
            let exit = nodes["exit"]?.randomElement()
        else {
            throw FramedConnectionError.decodingFailed("Directory returned no usable nodes")
        }
        return (entry, middle, exit)
    }

    private static func makeSetupPayload(
        pubKey: String,
        inner: [String: AnyCodable]
    ) throws -> [String: AnyCodable] {
        let setupKey = SecureRandom.bytes(16)
        let encKey = try RSACrypto.encryptOAEP(pem: pubKey, plaintext: setupKey)
        let innerJSON = try JSONSerialization.data(
            withJSONObject: AnyCodableHelpers.toJSONObject(inner),
            options: []
        )
        let encData = try AESCrypto.encrypt(key: setupKey, plaintext: innerJSON)
        return [
            "encrypted_key": AnyCodable(encKey.base64EncodedString()),
            "encrypted_data": AnyCodable(encData.base64EncodedString())
        ]
    }

    // MARK: Public API

    func sendChat(type: String, data: [String: AnyCodable]) async throws {
        let envelope = try encodeEnvelope(type: type, data: data)
        let response = try await sendRelay(payload: envelope)
        if let response, !response.isEmpty {
            try deliverPayload(response)
        }
    }

    func receiveChat() async throws -> ChatEnvelope? {
        if closed && inbox.isEmpty {
            return nil
        }
        if !inbox.isEmpty {
            switch inbox.removeFirst() {
            case .success(let env): return env
            case .failure(let err): throw err
            }
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append { result in
                switch result {
                case .success(let env): cont.resume(returning: env)
                case .failure(let err): cont.resume(throwing: err)
                }
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        pollTask?.cancel()
        Task { await connection.close() }
        for waiter in waiters { waiter(.success(nil)) }
        waiters.removeAll()
    }

    // MARK: Relay & poll plumbing

    private func acquireRelayLock() async {
        if !relayLocked {
            relayLocked = true
            return
        }
        await withCheckedContinuation { cont in
            relayWaiters.append(cont)
        }
    }

    private func releaseRelayLock() {
        if let next = relayWaiters.first {
            relayWaiters.removeFirst()
            next.resume()
        } else {
            relayLocked = false
        }
    }

    private func sendRelay(payload: Data) async throws -> Data? {
        await acquireRelayLock()
        defer { releaseRelayLock() }

        let layered = try onionEncrypt(payload)
        let body: [String: AnyCodable] = [
            "type": AnyCodable("RELAY"),
            "circuit_id": AnyCodable(circuitID),
            "data": AnyCodable(layered.base64EncodedString())
        ]
        let bodyData = try JSONSerialization.data(
            withJSONObject: AnyCodableHelpers.toJSONObject(body),
            options: []
        )
        try await connection.sendFramed(bodyData)

        let respBytes = try await connection.receiveFramed()
        guard
            let respObj = try JSONSerialization.jsonObject(with: respBytes) as? [String: Any]
        else {
            throw FramedConnectionError.decodingFailed("RELAY_RESPONSE malformed")
        }
        if let err = respObj["error"] as? String {
            throw FramedConnectionError.connectionFailed("Circuit error: \(err)")
        }
        guard
            let b64 = respObj["data"] as? String,
            let enc = Data(base64Encoded: b64)
        else {
            return nil
        }
        return try onionDecrypt(enc)
    }

    private func onionEncrypt(_ plaintext: Data) throws -> Data {
        var enc = try AESCrypto.encrypt(key: k3, plaintext: plaintext)
        enc = try AESCrypto.encrypt(key: k2, plaintext: enc)
        enc = try AESCrypto.encrypt(key: k1, plaintext: enc)
        return enc
    }

    private func onionDecrypt(_ ciphertext: Data) throws -> Data {
        var dec = try AESCrypto.decrypt(key: k1, ciphertext: ciphertext)
        dec = try AESCrypto.decrypt(key: k2, ciphertext: dec)
        dec = try AESCrypto.decrypt(key: k3, ciphertext: dec)
        return dec
    }

    /// The exit node strips the chat server's 4-byte frame before encrypting,
    /// so the decrypted bytes are a single bare JSON envelope.
    private func deliverPayload(_ data: Data) throws {
        let envelope = try JSONDecoder().decode(ChatEnvelope.self, from: data)
        deliver(.success(envelope))
    }

    private func deliver(_ result: Result<ChatEnvelope, Error>) {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            switch result {
            case .success(let env): waiter(.success(env))
            case .failure(let err): waiter(.failure(err))
            }
        } else {
            inbox.append(result)
        }
    }

    // MARK: Poll loop

    private func startPollLoop() {
        pollTask = Task { [weak self] in
            while let self {
                if Task.isCancelled { return }
                if await self.closed { return }
                do {
                    try await self.pollOnce()
                } catch {
                    await self.deliverError(error)
                    return
                }
            }
        }
    }

    private func deliverError(_ error: Error) {
        deliver(.failure(error))
    }

    private func pollOnce() async throws {
        let response = try await sendRelay(payload: Data())
        if let response, !response.isEmpty {
            try deliverPayload(response)
        }
    }
}

// MARK: - Helpers

nonisolated private func encodeEnvelope(type: String, data: [String: AnyCodable]) throws -> Data {
    let envelope: [String: AnyCodable] = [
        "type": AnyCodable(type),
        "data": AnyCodable(data)
    ]
    return try JSONSerialization.data(
        withJSONObject: AnyCodableHelpers.toJSONObject(envelope),
        options: []
    )
}

/// Bridges the `AnyCodable` representation into the JSON-foundation
/// representation that `JSONSerialization` requires.
nonisolated enum AnyCodableHelpers {
    static func toJSONObject(_ dict: [String: AnyCodable]) -> [String: Any] {
        dict.mapValues { unwrap($0.value) }
    }

    private static func unwrap(_ value: Any) -> Any {
        switch value {
        case let v as [String: AnyCodable]: return v.mapValues { unwrap($0.value) }
        case let v as [AnyCodable]: return v.map { unwrap($0.value) }
        default: return value
        }
    }
}
