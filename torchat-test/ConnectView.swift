//
//  ConnectView.swift
//  torchat-test
//
//  Sheet that gathers username + transport settings and dispatches `connect()`.
//  Styled as a standard macOS Form.
//

import SwiftUI

struct ConnectView: View {
    @Bindable var client: ChatClient
    @Environment(\.dismiss) private var dismiss

    @State private var isWorking = false

    var body: some View {
        VStack(spacing: 0) {
            header

            Form {
                Section("Identity") {
                    TextField("Username", text: $client.settings.username, prompt: Text("e.g. alice"))
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }

                Section("Transport") {
                    Picker("Mode", selection: $client.settings.useTor) {
                        Text("Direct").tag(false)
                        Text("Tor (3-hop circuit)").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if client.settings.useTor {
                        TextField("Directory host", text: $client.settings.directoryHost)
                            .textFieldStyle(.roundedBorder)
                        TextField("Directory port", text: $client.settings.directoryPort)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 120, alignment: .leading)
                    }
                }

                Section("Chat server") {
                    TextField("Chat host", text: $client.settings.chatHost)
                        .textFieldStyle(.roundedBorder)
                    TextField("Chat port", text: $client.settings.chatPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 120, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 280)

            footer
        }
        .frame(minWidth: 440, idealWidth: 480, minHeight: 520, idealHeight: 620)
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            Text("Connect to TorChat")
                .font(.title2.weight(.semibold))
            Text("Configure your identity and how you want to reach the network.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.top, 20)
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer()
            Button("Cancel", role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                Task {
                    isWorking = true
                    await client.connect()
                    isWorking = false
                    if client.isConnected { dismiss() }
                }
            } label: {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .progressViewStyle(.circular)
                } else {
                    Text("Connect")
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(!canConnect || isWorking)
        }
        .padding(16)
    }

    private var canConnect: Bool {
        !client.settings.username.trimmingCharacters(in: .whitespaces).isEmpty
            && !client.settings.chatHost.trimmingCharacters(in: .whitespaces).isEmpty
            && !client.settings.chatPort.trimmingCharacters(in: .whitespaces).isEmpty
            && (!client.settings.useTor || (
                !client.settings.directoryHost.trimmingCharacters(in: .whitespaces).isEmpty
                && !client.settings.directoryPort.trimmingCharacters(in: .whitespaces).isEmpty
            ))
    }
}

#Preview {
    ConnectView(client: ChatClient())
}
