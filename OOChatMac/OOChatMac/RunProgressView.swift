import SwiftUI
import SharedCore

struct RunProgressView: View {
    let progress: AgentRunProgress
    var excludedActionIDs: Set<String> = []
    private var actions: [AgentRunProgress.Action] { progress.actions.filter { !excludedActionIDs.contains($0.id) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !actions.isEmpty {
                Text("Agent activity").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(actions) { action in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        if action.status == .running { ProgressView().controlSize(.small) }
                        else {
                            Image(systemName: action.status == .completed ? "checkmark.circle" : "exclamationmark.circle")
                                .foregroundStyle(action.status == .completed ? Color.green : Color.orange)
                        }
                        Text(action.title).font(.callout.weight(.medium))
                        Spacer(minLength: 8)
                        Text(action.status.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                    }
                    if !action.arguments.isEmpty || !action.result.isEmpty {
                        DisclosureGroup("Details") {
                            VStack(alignment: .leading, spacing: 8) {
                                if !action.arguments.isEmpty {
                                    Text("Arguments").font(.caption.bold())
                                    Text(action.arguments).font(.caption.monospaced()).textSelection(.enabled)
                                }
                                if !action.result.isEmpty {
                                    Text("Result").font(.caption.bold())
                                    Text(action.result).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(12).background(OOChatStyle.paleGreen, in: RoundedRectangle(cornerRadius: 8))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
