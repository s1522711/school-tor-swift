//
//  Models.swift
//  torchat-test
//
//  Protocol message models matching school-tor's chat protocol.
//  All messages travel as JSON inside the wire envelope:
//      { "type": "MessageType", "data": { ... } }
//

import Foundation

// MARK: - Chat envelope

nonisolated struct ChatEnvelope: Codable, Sendable {
    let type: String
    let data: [String: AnyCodable]?
}

// MARK: - Server-pushed payloads (deserialised individually based on type)

nonisolated struct RoomInfoPayload: Codable, Sendable {
    let roomCode: String
    let users: [String]

    enum CodingKeys: String, CodingKey {
        case roomCode = "room_code"
        case users
    }
}

nonisolated struct UserChangePayload: Codable, Sendable {
    let username: String
    let roomCode: String

    enum CodingKeys: String, CodingKey {
        case username
        case roomCode = "room_code"
    }
}

nonisolated struct RoomLeftPayload: Codable, Sendable {
    let roomCode: String

    enum CodingKeys: String, CodingKey {
        case roomCode = "room_code"
    }
}

nonisolated struct IncomingMessagePayload: Codable, Sendable {
    let fromUsername: String
    let message: String

    enum CodingKeys: String, CodingKey {
        case fromUsername = "from_username"
        case message
    }
}

nonisolated struct IncomingFilePayload: Codable, Sendable {
    let fromUsername: String
    let filename: String
    let filedata: String

    enum CodingKeys: String, CodingKey {
        case fromUsername = "from_username"
        case filename
        case filedata
    }
}

nonisolated struct StatsPayload: Codable, Sendable {
    let totalMessages: Int
    let totalFiles: Int
    let totalUsers: Int
    let totalRooms: Int

    enum CodingKeys: String, CodingKey {
        case totalMessages = "total_messages"
        case totalFiles = "total_files"
        case totalUsers = "total_users"
        case totalRooms = "total_rooms"
    }
}

nonisolated struct ErrorPayload: Codable, Sendable {
    let errorMessage: String

    enum CodingKeys: String, CodingKey {
        case errorMessage = "error_message"
    }
}

// MARK: - Local chat message model

struct ChatMessage: Identifiable, Hashable, Sendable {
    enum Kind: Hashable {
        case message(String)
        case file(name: String, base64: String)
        case system(String)
    }

    let id = UUID()
    let author: String
    let kind: Kind
    let timestamp: Date
    let isLocal: Bool

    var preview: String {
        switch kind {
        case .message(let text): return text
        case .file(let name, _): return "Sent file \(name)"
        case .system(let text): return text
        }
    }
}

// MARK: - Directory protocol models

nonisolated struct DirectoryNode: Codable, Hashable, Sendable {
    let nodeType: String
    let host: String
    let port: Int
    let publicKey: String

    enum CodingKeys: String, CodingKey {
        case nodeType = "node_type"
        case host
        case port
        case publicKey = "public_key"
    }
}

nonisolated struct DirectoryResponse: Codable, Sendable {
    let nodes: [String: [DirectoryNode]]
}

// MARK: - AnyCodable (minimal — preserves JSON values across encode/decode)

nonisolated struct AnyCodable: Codable, Hashable, @unchecked Sendable {
    let value: Any

    init(_ value: Any) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            self.value = bool
        } else if let int = try? container.decode(Int.self) {
            self.value = int
        } else if let double = try? container.decode(Double.self) {
            self.value = double
        } else if let string = try? container.decode(String.self) {
            self.value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            self.value = array
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            self.value = dict
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull: try container.encodeNil()
        case let bool as Bool: try container.encode(bool)
        case let int as Int: try container.encode(int)
        case let double as Double: try container.encode(double)
        case let string as String: try container.encode(string)
        case let array as [AnyCodable]: try container.encode(array)
        case let dict as [String: AnyCodable]: try container.encode(dict)
        case let array as [Any]: try container.encode(array.map(AnyCodable.init))
        case let dict as [String: Any]:
            try container.encode(dict.mapValues(AnyCodable.init))
        default:
            throw EncodingError.invalidValue(
                value,
                EncodingError.Context(
                    codingPath: container.codingPath,
                    debugDescription: "Unsupported JSON value: \(type(of: value))"
                )
            )
        }
    }

    static func == (lhs: AnyCodable, rhs: AnyCodable) -> Bool {
        switch (lhs.value, rhs.value) {
        case (is NSNull, is NSNull): return true
        case let (l as Bool, r as Bool): return l == r
        case let (l as Int, r as Int): return l == r
        case let (l as Double, r as Double): return l == r
        case let (l as String, r as String): return l == r
        case let (l as [AnyCodable], r as [AnyCodable]): return l == r
        case let (l as [String: AnyCodable], r as [String: AnyCodable]): return l == r
        default: return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch value {
        case let v as Bool: hasher.combine(v)
        case let v as Int: hasher.combine(v)
        case let v as Double: hasher.combine(v)
        case let v as String: hasher.combine(v)
        case let v as [AnyCodable]: hasher.combine(v)
        case let v as [String: AnyCodable]: hasher.combine(v)
        default: hasher.combine(0)
        }
    }
}
