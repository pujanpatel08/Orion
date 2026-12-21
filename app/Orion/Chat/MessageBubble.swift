import SwiftUI

/// One turn as a chat bubble: the owner on the right in the accent colour, Orion on the left.
struct MessageBubble: View {
    let turn: ChatStore.Turn

    private var isUser: Bool { turn.role == .user }
    private var waiting: Bool { !isUser && turn.state == .streaming && turn.text.isEmpty }

    var body: some View {
        BubbleRow(trailing: isUser) { bubble }
    }

    @ViewBuilder private var bubble: some View {
        Group {
            if waiting {
                TypingDots()
            } else {
                Text(turn.text + (turn.state == .cancelled ? " (stopped)" : ""))
                    .textSelection(.enabled)
                    .foregroundStyle(textStyle)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(isUser ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var textStyle: AnyShapeStyle {
        if isUser { return AnyShapeStyle(Color.white) }
        return turn.state == .error || turn.state == .cancelled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.15)) { context in
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 3
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(.secondary).frame(width: 6, height: 6)
                        .opacity(i == phase ? 1 : 0.35)
                }
            }
        }
        .accessibilityLabel("Orion is thinking")
    }
}

/// Aligns its one child to a side and caps the child's width at 80% of the row.
private struct BubbleRow: Layout {
    let trailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        let size = subviews.first?.sizeThatFits(.init(width: width * 0.8, height: proposal.height)) ?? .zero
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let sub = subviews.first else { return }
        let size = sub.sizeThatFits(.init(width: bounds.width * 0.8, height: nil))
        let x = trailing ? bounds.maxX - size.width : bounds.minX
        sub.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(size))
    }
}
