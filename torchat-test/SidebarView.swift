//
//  SidebarView.swift
//  torchat-test
//
//  Sidebar listing the active room, members, and aggregate stats. Uses the
//  standard macOS List style.
//

import SwiftUI

struct SidebarView: View {
    @Bindable var client: ChatClient
    @Binding var showingConnectSheet: Bool
    @Binding var showingJoinSheet: Bool

    var body: some View {
        List {
            Section("Status") {
                StatusRow(client: client)
                if let stats = client.stats {
                    StatRow(label: "Messages", value: "\(stats.totalMessages)")
                    StatRow(label: "Files", value: "\(stats.totalFiles)")
                    StatRow(label: "Users seen", value: "\(stats.totalUsers)")
                    StatRow(label: "Rooms", value: "\(stats.totalRooms)")
                }
                if client.isConnected {
                    Button {
                        Task { await client.refreshStats() }
                    } label: {
                        Label("Refresh Stats", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }
            }

            if client.isInRoom, let code = client.roomCode {
                Section("Room") {
                    RoomCodeRow(code: code)
                }

                Section("Members") {
                    ForEach(client.members, id: \.self) { name in
                        Label {
                            Text(name)
                                .fontWeight(name == client.settings.username ? .semibold : .regular)
                        } icon: {
                            Image(systemName: "person.crop.circle.fill")
                                .foregroundStyle(name == client.settings.username ? .blue : .secondary)
                        }
                    }
                }
            } else if client.isConnected {
                Section("Rooms") {
                    Button {
                        Task { await client.createRoom() }
                    } label: {
                        Label("Create a Room", systemImage: "square.and.pencil")
                    }
                    .disabled(client.settings.username.isEmpty)

                    Button {
                        showingJoinSheet = true
                    } label: {
                        Label("Join by Code…", systemImage: "person.crop.circle.badge.plus")
                    }
                    .disabled(client.settings.username.isEmpty)
                }
            } else {
                Section {
                    Button {
                        showingConnectSheet = true
                    } label: {
                        Label("Connect…", systemImage: "bolt.fill")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct RoomCodeRow: View {
    let code: String
    @State private var justCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(code)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .foregroundStyle(.primary)
            Button {
                copy()
            } label: {
                Label(justCopied ? "Copied" : "Copy Code",
                      systemImage: justCopied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy room code to clipboard")
        }
        .padding(.vertical, 2)
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
        justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            justCopied = false
        }
    }
}

private struct StatusRow: View {
    let client: ChatClient

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch client.status {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }

    private var text: String {
        switch client.status {
        case .connected:
            return client.settings.useTor ? "Connected (Tor)" : "Connected (Direct)"
        case .connecting(let m): return m
        case .failed(let m): return "Disconnected — \(m)"
        case .disconnected: return "Disconnected"
        }
    }
}

private struct StatRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
    }
}
