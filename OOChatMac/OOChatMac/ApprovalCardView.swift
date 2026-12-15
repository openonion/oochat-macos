import SwiftUI
import SharedCore

/// A tool call the agent is waiting on, with approve / reject controls.
struct ApprovalCardView: View {
    let request: ApprovalRequest
    let isResponding: Bool
    let onDecision: (ApprovalDecision) -> Void
    @State private var feedback = ""
    @Environment(\.colorScheme) private var colorScheme

    /// Dark brand green on light backgrounds, brand-500 (#22c55e) on dark ones.
    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.13, green: 0.77, blue: 0.37) : OOChatStyle.green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Approval needed", systemImage: "hand.raised")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)

            Text(request.description.isEmpty ? "The agent wants to use \(request.tool)." : request.description)
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text(request.tool).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(request.arguments.sorted { $0.key < $1.key }, id: \.key) { argument in
                    Text("\(argument.key): \(Self.display(argument.value))")
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))

            if request.batchRemainingCount > 0 {
                Text("+\(request.batchRemainingCount) more queued after this")
                    .font(.caption).foregroundStyle(.secondary)
            }

            TextField("Optional feedback for the agent", text: $feedback)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                Button("Approve once") { onDecision(.approve(.once)) }
                    .buttonStyle(.borderedProminent)
                Button("Approve for session") { onDecision(.approve(.session)) }
                if isResponding {
                    ProgressView().controlSize(.small)
                    Text("Sending…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Explain") { onDecision(.reject(.explain, feedback: feedback)) }
                Button("Reject", role: .destructive) { onDecision(.reject(.hard, feedback: feedback)) }
            }
            .tint(accent)
            .disabled(isResponding)
        }
        .padding(16)
        .background(OOChatStyle.paleGreen, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.4)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Approval needed for \(request.tool)")
    }

    private static func display(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): return text
        case .number(let number): return number.formatted()
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            let data = (try? JSONEncoder().encode(value)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }
}

private extension ApprovalRequest {
    /// Fake request for previews only, shaped like a real approval_needed frame.
    static var preview: ApprovalRequest {
        let frame = try! AgentFrame(fields: [
            "type": .string("approval_needed"),
            "tool_call_id": .string("call_1"),
            "tool": .string("bash"),
            "arguments": .object(["command": .string("npm install --save express")]),
            "description": .string("Install the express package"),
            "batch_remaining": .array([.object([:]), .object([:])]),
        ])
        return ApprovalRequest(frame: frame)!
    }
}

#Preview("Light") {
    ApprovalCardView(request: .preview, isResponding: false) { _ in }
        .padding()
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light)
}

#Preview("Dark") {
    ApprovalCardView(request: .preview, isResponding: false) { _ in }
        .padding()
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark)
}

#Preview("Dark, sending") {
    ApprovalCardView(request: .preview, isResponding: true) { _ in }
        .padding()
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .dark)
}
