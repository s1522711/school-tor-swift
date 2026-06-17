//
//  ChatPaneView.swift
//  torchat-test
//
//  Conversation view: scrollable transcript on top, composer on the bottom.
//

import SwiftUI
import UniformTypeIdentifiers

struct ChatPaneView: View {
    @Bindable var client: ChatClient
    @State private var draft: String = ""
    @State private var showingFileImporter = false

    var body: some View {
        VStack(spacing: 0) {
            if client.isInRoom {
                transcript
                Divider()
                composer
            } else {
                emptyState
            }
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(client.messages) { msg in
                        MessageRow(message: msg, currentUser: client.settings.username)
                            .id(msg.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: client.messages.count) { _, _ in
                if let last = client.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                showingFileImporter = true
            } label: {
                Image(systemName: "paperclip")
            }
            .buttonStyle(.borderless)
            .help("Attach a file")
            .keyboardShortcut("u", modifiers: [.command])

            TextField("Message", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .onSubmit(submit)

            Button {
                submit()
            } label: {
                Image(systemName: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Send (⌘↩)")
        }
        .padding(12)
        .background(.bar)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await client.sendFile(url: url) }
                }
            case .failure(let error):
                client.lastError = error.localizedDescription
            }
        }
    }

    private func submit() {
        let text = draft
        draft = ""
        Task { await client.sendMessage(text) }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 56, weight: .regular))
                .foregroundStyle(.secondary)
            Text(emptyTitle)
                .font(.title2.weight(.semibold))
            Text(emptySubtitle)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var emptyTitle: String {
        client.isConnected ? "No Room Selected" : "Not Connected"
    }

    private var emptySubtitle: String {
        client.isConnected
            ? "Create a new room or join an existing one to start chatting."
            : "Choose Connect from the toolbar to join the chat network."
    }
}

// MARK: - Message row

private struct MessageRow: View {
    let message: ChatMessage
    let currentUser: String

    var body: some View {
        switch message.kind {
        case .system(let text):
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
        case .message(let text):
            bubble {
                Text(text)
                    .textSelection(.enabled)
            }
        case .file(let name, let base64):
            bubble {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill")
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).fontWeight(.medium)
                        Text(sizeHint(base64: base64))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !message.isLocal {
                        Button("Save…") { save(name: name, base64: base64) }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func bubble<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let isLocal = message.isLocal
        HStack {
            if isLocal { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                if !isLocal {
                    Text(message.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                content()
                Text(message.timestamp, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isLocal ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
            )
            .frame(maxWidth: 480, alignment: isLocal ? .trailing : .leading)
            if !isLocal { Spacer(minLength: 40) }
        }
    }

    private func sizeHint(base64: String) -> String {
        let bytes = Double(base64.count) * 3.0 / 4.0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func save(name: String, base64: String) {
        guard let data = Data(base64Encoded: base64) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url)
        }
    }
}
