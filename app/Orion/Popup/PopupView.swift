import SwiftUI

struct PopupView: View {
    let model: PopupModel
    let chat: ChatController
    let status: () -> String
    @FocusState private var focused: Bool
    @State private var transcriptHeight: CGFloat = 0

    static let maxHeight: CGFloat = 480
    private static let inputHeight: CGFloat = 64

    var body: some View {
        @Bindable var model = model
        let statusText = status()
        let showStatus = !statusText.hasPrefix("Qwen ready")
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TextField("Ask Orion", text: $model.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22))
                    .focused($focused)
                    .onSubmit { Task { await chat.submit() } }
                if model.activeRequestId != nil {
                    Button("Stop") { Task { await chat.stop() } }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: Self.inputHeight)

            if showStatus || !model.turns.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if showStatus {
                            Text(statusText).font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(model.turns) { turn in
                            TurnRow(turn: turn)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptHeight = $0 }
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: min(transcriptHeight, Self.maxHeight - Self.inputHeight - 1))
            }
        }
        .frame(width: 560)
        .background(.thickMaterial)   // the panel itself is clear; never show the window behind
        .onAppear { focused = true }
        .onChange(of: model.focusTick) { focused = true }
    }
}

private struct TurnRow: View {
    let turn: PopupModel.Turn

    var body: some View {
        switch turn.role {
        case .user:
            Text(turn.text)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        case .assistant:
            Text(turn.text + (turn.state == .cancelled ? " (stopped)" : ""))
                .foregroundStyle(turn.state == .error ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}
