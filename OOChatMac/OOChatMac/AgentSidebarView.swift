import SwiftUI
import SharedCore

struct AgentSidebarView: View {
    let agents: [AgentConnectionModel]
    @Binding var selection: UUID?
    @AppStorage("appearance") private var appearance = "system"
    @State private var expandedAgents: Set<UUID> = []
    let addAgent: () -> Void
    let settings: () -> Void
    let deleteAgent: (AgentConnectionModel) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image("onion-svgrepo-com").resizable().scaledToFit().frame(width: 25, height: 25)
                Text("oo-chat").font(.custom(OOChatStyle.titleFont, size: 20))
                Spacer()
            }.padding(20)
            List{
                Section("AGENTS LIST • \(agents.count) ONLINE") {
                    Spacer()
                    if agents.isEmpty {
                        VStack(alignment: .center, spacing: 7) {
                            Image(systemName: "sparkles.2").frame(maxWidth: .infinity, alignment: .center)
                            Text("No agents yet").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                    }
                    ForEach(agents) { agent in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack{
                                Label(agent.name, systemImage: "infinity").font(.headline)
                                Spacer()
                                Button{
                                    if expandedAgents.contains(agent.id){
                                        expandedAgents.remove(agent.id)
                                    }else{
                                        expandedAgents.insert(agent.id)
                                    }
                                }label:{
                                    Image(systemName: expandedAgents.contains(agent.id) ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Show or Hide Chat History")

                            }
                            HStack(spacing: 5) {
                                Circle().fill(agent.state == .connected || agent.state == .working ? .green : .orange)
                                    .frame(width: 6, height: 6)
                                Text(agent.statusText).font(.custom(OOChatStyle.numberFont, size: 10))
                            }.foregroundStyle(.secondary)
                            Text(agent.shortAddress).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            if expandedAgents.contains(agent.id){
                                Divider()
                                
                                if agent.visibleSessions.isEmpty{
                                    Text("No previous chats").font(.caption).foregroundStyle(.secondary).padding(.leading,20)
                                }else{
                                    ForEach(agent.visibleSessions){ session in
                                        Button{
                                            selection = agent.id
                                            Task{
                                                await agent.openSession(session.id)
                                            }
                                        }label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "bubble").foregroundStyle(.secondary)
                                                Text(session.title.isEmpty ? "Untitled Chat" : session.title)
                                                    .font(.callout)
                                                    .lineLimit(1)
                                                
                                                Spacer()
                                            }
                                            .padding(.leading, 20)
                                            .padding(.vertical, 5)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }.padding(.vertical, 6).contentShape(Rectangle()).onTapGesture{
                            selection = agent.id
                            if expandedAgents.contains(agent.id){
                                expandedAgents.remove(agent.id)
                            }else{
                                expandedAgents.insert(agent.id)
                            }
                        }
                        .tag(agent.id).listRowBackground(Color.clear)
                        .contextMenu {
                            Button("Delete agent", role: .destructive) { deleteAgent(agent) }
                        }
                    }
                }
            }.listStyle(.sidebar).environment(\.defaultMinListRowHeight,0)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Button(action: addAgent) { Label("Add agent", systemImage: "plus") }
                if let selected = agents.first(where: { $0.id == selection }) {
                    Button(role: .destructive) { deleteAgent(selected) } label: {
                        Label("Delete agent", systemImage: "trash")
                    }
                }
                Button(action: settings) { Label("Settings", systemImage: "gearshape") }.foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .background(appearance == "light" ? OOChatStyle.lightPanels : appearance == "dark" ? OOChatStyle.darkPanels : nil)
    }
}
