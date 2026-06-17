//
//  ChatClient.swift
//  torchat-test
//
//  Observable view model that bridges the SwiftUI layer and the underlying
//  ``ChatTransport``. Lives on the main actor; all network work happens off-
//  main via async calls into the transport actor.
//

import Foundation
import Observation

@MainActor
@Observable
final class ChatClient {

    // MARK: - Connection settings (persisted across sessions)

    struct ConnectionSettings: Equatable, Codable {
        var useTor: Bool = false
        var chatHost: String = "127.0.0.1"
        var chatPort: String = "8001"
        var directoryHost: String = "127.0.0.1"
        var directoryPort: String = "8000"
        var username: String = ""
    }

    enum Status: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case failed(String)
    }

    enum RoomStatus: Equatable {
        case none
        case creating
        case joining
        case inRoom(code: String)
    }

    // MARK: - Observable state

    var settings = ConnectionSettings()
    var status: Status = .disconnected
    var roomStatus: RoomStatus = .none
    var members: [String] = []
    var messages: [ChatMessage] = []
    var stats: StatsPayload?
    var lastError: String?
    var pendingFileImport: Bool = false

    /// `true` while a transport is established (independent of room state).
    var isConnected: Bool {
        if case .connected = status { return true }
        return false
    }

    /// `true` while the client is in an active room.
    var isInRoom: Bool {
        if case .inRoom = roomStatus { return true }
        return false
    }

    var roomCode: String? {
        if case .inRoom(let code) = roomStatus { return code }
        return nil
    }

    // MARK: - Internals

    private var transport: (any ChatTransport)?
    private var receiveTask: Task<Void, Never>?

    // MARK: - Persistence

    private static let settingsKey = "torchat.settings"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(ConnectionSettings.self, from: data) {
            self.settings = saved
        }
    }

    func persistSettings() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    // MARK: - Connect / disconnect

    func connect() async {
        await disconnect()
        lastError = nil
        persistSettings()

        guard let chatPort = UInt16(settings.chatPort.trimmingCharacters(in: .whitespaces)) else {
            status = .failed("Invalid chat port")
            return
        }

        do {
            if settings.useTor {
                guard let dsPort = UInt16(settings.directoryPort.trimmingCharacters(in: .whitespaces)) else {
                    status = .failed("Invalid directory port")
                    return
                }
                status = .connecting("Building Tor circuit…")
                let t = try await TorTransport(
                    directoryHost: settings.directoryHost,
                    directoryPort: dsPort,
                    chatHost: settings.chatHost,
                    chatPort: chatPort
                )
                transport = t
            } else {
                status = .connecting("Connecting to chat server…")
                let t = try await DirectTransport(
                    host: settings.chatHost,
                    port: chatPort
                )
                transport = t
            }
            status = .connected
            startReceiver()
        } catch {
            status = .failed(error.localizedDescription)
            transport = nil
        }
    }

    func disconnect() async {
        receiveTask?.cancel()
        receiveTask = nil
        if let transport {
            await transport.close()
        }
        transport = nil
        roomStatus = .none
        members.removeAll()
        messages.removeAll()
        if case .connected = status {
            status = .disconnected
        }
    }

    private func startReceiver() {
        guard let transport else { return }
        receiveTask = Task { [weak self] in
            while let self {
                if Task.isCancelled { return }
                do {
                    guard let envelope = try await transport.receiveChat() else { return }
                    self.handle(envelope: envelope)
                } catch {
                    self.handle(receiveError: error)
                    return
                }
            }
        }
    }

    private func handle(receiveError: Error) {
        lastError = receiveError.localizedDescription
        if isConnected {
            status = .failed(receiveError.localizedDescription)
        }
        Task { await disconnect() }
    }

    // MARK: - Inbound message dispatch

    private func handle(envelope: ChatEnvelope) {
        let dataDict = envelope.data ?? [:]
        let dataJSON = (try? JSONSerialization.data(
            withJSONObject: AnyCodableHelpers.toJSONObject(dataDict),
            options: []
        )) ?? Data()

        switch envelope.type {
        case "RoomCreated":
            if let payload = try? JSONDecoder().decode(RoomInfoPayload.self, from: dataJSON) {
                roomStatus = .inRoom(code: payload.roomCode)
                members = payload.users
                messages.append(.init(
                    author: "system",
                    kind: .system("Room \(payload.roomCode) created"),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "RoomJoined":
            if let payload = try? JSONDecoder().decode(RoomInfoPayload.self, from: dataJSON) {
                roomStatus = .inRoom(code: payload.roomCode)
                members = payload.users
                messages.append(.init(
                    author: "system",
                    kind: .system("Joined room \(payload.roomCode)"),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "UserJoined":
            if let payload = try? JSONDecoder().decode(UserChangePayload.self, from: dataJSON) {
                if !members.contains(payload.username) {
                    members.append(payload.username)
                }
                messages.append(.init(
                    author: "system",
                    kind: .system("\(payload.username) joined"),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "UserLeft":
            if let payload = try? JSONDecoder().decode(UserChangePayload.self, from: dataJSON) {
                members.removeAll { $0 == payload.username }
                messages.append(.init(
                    author: "system",
                    kind: .system("\(payload.username) left"),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "RoomLeft":
            roomStatus = .none
            members.removeAll()
            messages.append(.init(
                author: "system",
                kind: .system("Left the room"),
                timestamp: .now,
                isLocal: false
            ))
        case "IncomingMessage":
            if let payload = try? JSONDecoder().decode(IncomingMessagePayload.self, from: dataJSON) {
                messages.append(.init(
                    author: payload.fromUsername,
                    kind: .message(payload.message),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "IncomingFile":
            if let payload = try? JSONDecoder().decode(IncomingFilePayload.self, from: dataJSON) {
                messages.append(.init(
                    author: payload.fromUsername,
                    kind: .file(name: payload.filename, base64: payload.filedata),
                    timestamp: .now,
                    isLocal: false
                ))
            }
        case "Stats":
            if let payload = try? JSONDecoder().decode(StatsPayload.self, from: dataJSON) {
                stats = payload
            }
        case "Error":
            if let payload = try? JSONDecoder().decode(ErrorPayload.self, from: dataJSON) {
                lastError = payload.errorMessage
            }
        case "Ack":
            break // handled at the transport layer in Tor mode; ignore in direct mode too.
        default:
            break
        }
    }

    // MARK: - Outbound commands

    func createRoom() async {
        guard let transport, !settings.username.trimmingCharacters(in: .whitespaces).isEmpty else {
            lastError = "Please pick a username first"
            return
        }
        roomStatus = .creating
        do {
            try await transport.sendChat(
                type: "CreateRoom",
                data: ["my_username": AnyCodable(settings.username)]
            )
        } catch {
            roomStatus = .none
            lastError = error.localizedDescription
        }
    }

    func joinRoom(code: String) async {
        guard let transport, !settings.username.trimmingCharacters(in: .whitespaces).isEmpty else {
            lastError = "Please pick a username first"
            return
        }
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            lastError = "Room code is empty"
            return
        }
        roomStatus = .joining
        do {
            try await transport.sendChat(
                type: "JoinRoom",
                data: [
                    "room_code": AnyCodable(trimmed),
                    "my_username": AnyCodable(settings.username)
                ]
            )
        } catch {
            roomStatus = .none
            lastError = error.localizedDescription
        }
    }

    func leaveRoom() async {
        guard let transport, isInRoom else { return }
        do {
            try await transport.sendChat(type: "LeaveRoom", data: [:])
        } catch {
            lastError = error.localizedDescription
        }
    }

    func sendMessage(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let transport, isInRoom else { return }
        messages.append(.init(
            author: settings.username,
            kind: .message(trimmed),
            timestamp: .now,
            isLocal: true
        ))
        do {
            try await transport.sendChat(
                type: "SendMessage",
                data: ["message": AnyCodable(trimmed)]
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    func sendFile(url: URL) async {
        guard let transport, isInRoom else { return }
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let b64 = data.base64EncodedString()
            let name = url.lastPathComponent
            messages.append(.init(
                author: settings.username,
                kind: .file(name: name, base64: b64),
                timestamp: .now,
                isLocal: true
            ))
            try await transport.sendChat(
                type: "SendFile",
                data: [
                    "filename": AnyCodable(name),
                    "filedata": AnyCodable(b64)
                ]
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshStats() async {
        guard let transport else { return }
        do {
            try await transport.sendChat(type: "GetStats", data: [:])
        } catch {
            lastError = error.localizedDescription
        }
    }
}
