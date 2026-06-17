//
//  ContentView.swift
//  torchat-test
//
//  Top-level NavigationSplitView. Sidebar shows connection / room state and
//  the member list; the detail pane is the conversation.
//

import SwiftUI

struct ContentView: View {
    @State private var client = ChatClient()
    @State private var showingConnectSheet = false
    @State private var showingJoinSheet = false
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            SidebarView(
                client: client,
                showingConnectSheet: $showingConnectSheet,
                showingJoinSheet: $showingJoinSheet
            )
            .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            ChatPaneView(client: client)
                .frame(minWidth: 480, minHeight: 360)
        }
        .navigationTitle(navigationTitle)
        .navigationSubtitle(navigationSubtitle)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showingConnectSheet) {
            ConnectView(client: client)
        }
        .sheet(isPresented: $showingJoinSheet) {
            JoinRoomView(client: client)
        }
        .task {
            if !client.isConnected {
                showingConnectSheet = true
            }
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { client.lastError != nil },
                set: { if !$0 { client.lastError = nil } }
            ),
            presenting: client.lastError
        ) { _ in
            Button("OK", role: .cancel) { client.lastError = nil }
        } message: { message in
            Text(message)
        }
    }

    private var navigationTitle: String {
        switch client.roomStatus {
        case .inRoom(let code): return code
        default: return "TorChat"
        }
    }

    private var navigationSubtitle: String {
        switch client.status {
        case .connected:
            return client.settings.useTor ? "Connected via Tor" : "Connected directly"
        case .connecting(let m): return m
        case .failed(let m): return "Disconnected — \(m)"
        case .disconnected: return "Not connected"
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if client.isInRoom {
                Button(role: .destructive) {
                    Task { await client.leaveRoom() }
                } label: {
                    Label("Leave Room", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .help("Leave the current room")
            } else if client.isConnected {
                Button {
                    Task { await client.createRoom() }
                } label: {
                    Label("New Room", systemImage: "square.and.pencil")
                }
                .help("Create a new room")
                .disabled(client.settings.username.isEmpty)

                Button {
                    showingJoinSheet = true
                } label: {
                    Label("Join Room", systemImage: "person.crop.circle.badge.plus")
                }
                .help("Join an existing room by code")
                .disabled(client.settings.username.isEmpty)
            }

            Button {
                if client.isConnected {
                    Task { await client.disconnect() }
                } else {
                    showingConnectSheet = true
                }
            } label: {
                Label(
                    client.isConnected ? "Disconnect" : "Connect",
                    systemImage: client.isConnected ? "bolt.slash" : "bolt.fill"
                )
            }
            .help(client.isConnected ? "Disconnect from the chat server" : "Open connection settings")
        }
    }
}

#Preview {
    ContentView()
        .frame(width: 900, height: 600)
}
