//
//  JoinRoomView.swift
//  torchat-test
//
//  Sheet for entering a room UUID and joining.
//

import SwiftUI

struct JoinRoomView: View {
    @Bindable var client: ChatClient
    @Environment(\.dismiss) private var dismiss
    @State private var code: String = ""

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text("Join a Room")
                    .font(.title2.weight(.semibold))
                Text("Paste the room code shared with you.")
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 16)

            TextField("Room code (UUID)", text: $code)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .padding(.horizontal, 24)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button("Join") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 420)
    }

    private func submit() {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task {
            await client.joinRoom(code: trimmed)
            dismiss()
        }
    }
}

#Preview {
    JoinRoomView(client: ChatClient())
}
