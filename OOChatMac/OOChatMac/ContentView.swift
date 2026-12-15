import SwiftUI
import SharedCore

enum OOChatStyle {
    static let green = Color(red: 0.08, green: 0.34, blue: 0.21)
    static let paleGreen = Color.green.opacity(0.07)
    
    static let darkBackground = Color(red: 0.0431, green: 0.0627, blue: 0.0510)
    static let lightBackground = Color(red: 0.835, green: 0.890, blue: 0.843)
    
    static let darkPanels = Color(red: 0.0627, green: 0.0941, blue: 0.0745)
    static let lightPanels = Color(red: 0.702, green: 0.8, blue: 0.7098)
    
    static let darkIcons = Color(red: 0.08627, green: 0.16078, blue: 0.11765);
    static let lightIcons = Color(red: 0.4, green: 0.6, blue: 0.4314);
    
    static let titleFont = "Georgia"
    static let numberFont = "Andale Mono"
}

struct ContentView: View {
    @State private var agents: [AgentConnectionModel] = SavedAgentStore.load().map {
        AgentConnectionModel(id: $0.id, agentAddress: $0.address, name: $0.name)
    }
    @State private var restored = false
    @State private var agentToDelete: AgentConnectionModel?
    @State private var selection: UUID?
    @State private var pendingAgent: AgentConnectionModel?
    @State private var showingSettings = false
    @State private var selectedSettingsTab: SettingsTab = .general
    @State private var showDetails = false
    @State private var showQRCode = false
    @State private var addressExpanded = true
    @State private var publicKeyExpanded = false
    @State private var addressCopied = false
    @State private var showingChat = true
    @State private var showingControl = true
    @State private var selectedWorkRoomID: String?
    @AppStorage("appearance") private var appearance = "system"
    private var selectedAgent: AgentConnectionModel? { agents.first { $0.id == selection } }
    
    var body: some View {
        NavigationSplitView {
            AgentSidebarView(agents: agents, selection: $selection,
                             addAgent: { pendingAgent = AgentConnectionModel() },
                             settings: { showingSettings = true },
                             deleteAgent: { agentToDelete = $0 })
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } detail: {
            HSplitView {
                if showingChat {
                    ChatView(model: selectedAgent, addAgent: { pendingAgent = AgentConnectionModel() },
                             openWorkRoom: { selectedWorkRoomID = $0 })
                        .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                if let roomID = selectedWorkRoomID, let agent = selectedAgent {
                    WorkRoomView(model: agent, roomID: roomID, close: { selectedWorkRoomID = nil })
                        .frame(minWidth: 360, idealWidth: 460, maxWidth: showingChat ? 600 : .infinity, maxHeight: .infinity)
                } else if showingControl {
                    ControlCenterView(model: selectedAgent, revealChat: { showingChat = true })
                        .frame(minWidth: 240, idealWidth: 290, maxWidth: showingChat ? 360 : .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(selectedAgent?.name ?? "oo-chat agent space")
            .toolbar {
                ToolbarItem {
                    Button {
                        withAnimation(.easeOut(duration: 0.3)) {
                            showingChat.toggle()
                            if !showingChat { showingControl = true }
                        }
                    } label: {
                        Label(showingChat ? "Collapse Chat" : "Expand Chat",
                              systemImage: showingChat ? "arrow.left.to.line" : "arrow.right.to.line")
                    }
                    .help(showingChat ? "Collapse Chat" : "Expand Chat")
                    .accessibilityIdentifier("toggleChatPanel")
                }
                ToolbarItem {
                    Button {
                        withAnimation(.easeOut(duration: 0.3)) {
                            selectedWorkRoomID = nil
                            showingControl.toggle()
                            if !showingControl { showingChat = true }
                        }
                    } label: {
                        Label("Toggle Control Center", systemImage: showingControl ? "arrow.forward.to.line" : "arrow.backward.to.line")
                    }
                    .help("Show or hide Control Center")
                    .accessibilityIdentifier("toggleControlCenter")
                }
            }
        }
        .background(appearance == "light" ? OOChatStyle.lightBackground : appearance == "dark" ? OOChatStyle.darkBackground : nil)
        .tint(OOChatStyle.green)
        .frame(minWidth: 1200, minHeight: 800)
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .task {
            guard !restored else { return }
            restored = true
            selection = agents.first?.id
            await withTaskGroup(of: Void.self) { group in
                for agent in agents {
                    group.addTask { await agent.connect() }
                }
            }
        }
        .onChange(of: selection) { _, _ in selectedWorkRoomID = nil }
        .onChange(of: agents.map(\.savedRecord)) { _, records in
            SavedAgentStore.save(records)
        }
        .alert("Delete agent?", isPresented: Binding(
            get: { agentToDelete != nil },
            set: { if !$0 { agentToDelete = nil } }
        ), presenting: agentToDelete) { agent in
            Button("Delete", role: .destructive) {
                agents.removeAll { $0.id == agent.id }
                if selection == agent.id { selection = agents.first?.id }
                SavedAgentStore.save(agents.map(\.savedRecord))
                Task { await agent.disconnectAndForget() }
                agentToDelete = nil
            }
            Button("Cancel", role: .cancel) { agentToDelete = nil }
        } message: { agent in
            Text("Remove \(agent.name) from this Mac and disconnect it? You can add it again using its address.")
        }
        .sheet(item: $pendingAgent) { agent in
            AddAgentView(model: agent, existingAddresses: agents.map(\.agentAddress)) {
                agents.append(agent)
                SavedAgentStore.save(agents.map(\.savedRecord))
                selection = agent.id
                pendingAgent = nil
            }
        }
        .sheet(isPresented: $showingSettings, content: {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(SettingsTab.allCases){tab in
                        Button{
                            selectedSettingsTab = tab
                        }label:{
                            Label(tab.rawValue,systemImage: tab.icon).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(selectedSettingsTab == tab ? OOChatStyle.paleGreen: Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(16)
                .frame(width: 160)
                Divider()
                
                ScrollView{
                    VStack(alignment: .leading, spacing: 20) {
                        Label("Settings", systemImage: "gearshape.fill").font(.custom(OOChatStyle.titleFont, size: 20))
                        if selectedSettingsTab == .general{
                            VStack(alignment: .leading, spacing: 12) {
                                Label("Agent overview", systemImage: "square.grid.2x2").font(.headline)
                                if let model = selectedAgent {
                                    HStack {
                                        Text("Name: ").font(.custom(OOChatStyle.numberFont, size: 12))
                                        Spacer()
                                        Text(model.name).font(.custom(OOChatStyle.numberFont, size: 12))
                                    }
                                    HStack {
                                        Text("Status: ").font(.custom(OOChatStyle.numberFont, size: 12))
                                        Spacer()
                                        Text(model.statusText).font(.custom(OOChatStyle.numberFont, size: 12))
                                    }
                                    HStack{
                                        Text("Balance:").font(.custom(OOChatStyle.numberFont, size: 12))
                                        
                                        Spacer()
                                        
                                        if let balance = model.balance{
                                            Text(balance, format: .currency(code: "USD")).font(.custom(OOChatStyle.numberFont, size: 12))
                                        }else{
                                            Text("Unavailable").font(.custom(OOChatStyle.numberFont, size: 12)).foregroundStyle(.secondary)
                                        }
                                    }
                                    Button{
                                        showDetails = true
                                    }label: {
                                        HStack{
                                            Text("Agent Address and Public Key:").font(.custom(OOChatStyle.numberFont, size: 12))
                                            
                                            Spacer()
                                            Image(systemName: "square.and.arrow.up").font(.system(size: 18)).foregroundStyle(.secondary)
                                        }
                                        .padding(.vertical,8)
                                        .contentShape(Rectangle())
                                        
                                    }
                                    .buttonStyle(.plain)
                                    .help("View Agent Address & Public Key")
                                    .accessibilityLabel("View Agent Address & Public Key")
                                    
                                    Button { showQRCode = true } label: {
                                        Label("Show QR code", systemImage: "qrcode")
                                    }
                                    .accessibilityIdentifier("showAgentQRCode")
                                    .sheet(isPresented: $showQRCode) {
                                        AgentQRCodeView(name: model.name, address: model.agentAddress)
                                    }
                                    SessionOwnerView(presence: model.presence).padding(.top, 4)
                                } else {
                                        Text("No agent selected").font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(OOChatStyle.paleGreen, in: RoundedRectangle(cornerRadius: 8))
                        }
                        
                        if selectedSettingsTab == .appearance{
                            Divider()
                            
                            Label("Appearance", systemImage: "paintpalette").font(.custom(OOChatStyle.numberFont, size: 15))
                            HStack {
                                VStack {
                                    Image("DarkTheme").resizable().scaledToFit().frame(width: 70, height: 100).border(appearance == "system" ? Color.green : Color.clear, width: 3)
                                        .onTapGesture{
                                            appearance = "system"
                                        }
                                    Button("System") {
                                        appearance = "system"
                                    }
                                    .font(.custom(OOChatStyle.numberFont, size: 15))
                                }
                                
                                Spacer()
                                
                                VStack {
                                    Image("LightTheme").resizable().scaledToFit().frame(width: 70, height: 100).border(appearance == "light" ? Color.green : Color.clear, width: 3)
                                        .onTapGesture{
                                            appearance = "light"
                                        }
                                    Button("Light") {
                                        appearance = "light"
                                    }
                                    .font(.custom(OOChatStyle.numberFont, size: 15))
                                }
                                
                                Spacer()
                                
                                VStack {
                                    Image("DarkTheme").resizable().scaledToFit().frame(width: 70, height: 100).border(appearance == "dark" ? Color.green : Color.clear, width: 3)
                                        .onTapGesture{
                                            appearance = "dark"
                                        }
                                    Button("Dark") {
                                        appearance = "dark"
                                    }
                                    .font(.custom(OOChatStyle.numberFont, size: 15))
                                }
                            }
                        }
                        
                        Divider()
                        if selectedSettingsTab == .identity{
                            IdentitySettingsView {
                                // Reconnect every agent so it signs in with the imported identity.
                                Task {
                                    for agent in agents {
                                        await agent.disconnect()
                                        await agent.connect()
                                    }
                                }
                            }
                        }
                        
                        if selectedSettingsTab == .about{
                        
                            
                            Text("Client identity is stored in Keychain. Agent lists and chat history currently last for this app session.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Button("Done") { showingSettings = false
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        
                    }
                    .padding(24).frame(maxWidth: .infinity,alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 720, height: 600)
            .background(appearance == "light" ? OOChatStyle.lightPanels : appearance == "dark" ? OOChatStyle.darkPanels : nil)
        
            
            
            .sheet(isPresented: $showDetails){
                VStack(alignment: .leading, spacing: 20) {
                    HStack{
                        Text("Agent Identity Details").font(.title2.bold())
                        Spacer()
                        Button{
                            showDetails = false
                        }label:{
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                        .help("Close Identity Details")
                    }
                    
                    Divider()
                    
                    DisclosureGroup(isExpanded: $addressExpanded) {
                        VStack(alignment: .leading, spacing: 12) {
                            if let model = selectedAgent{
                                HStack(alignment: .top, spacing: 12) {
                                    Text(model.agentAddress).font(.system(.body, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    
                                    Spacer(minLength: 0)
                                    
                                    Button{
                                        NSPasteboard.general.clearContents()
                                        let copied = NSPasteboard.general.setString(model.agentAddress, forType: .string)
                                        addressCopied = copied
                                    }label:{
                                        Image(systemName: addressCopied ? "checkmark" : "doc.on.doc").foregroundStyle(addressCopied ? Color.green : Color.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(addressCopied ? "Address Copied" : "Copy Agent Address")
                                    .accessibilityLabel(addressCopied ? "Address Copied" : "Copy Agent Address")
                                }
                                
                                Text("This is the public address of the agent you are connected to:").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top,12)
                    }label:{
                        Label("Agent Address", systemImage: "key.horizontal").font(.headline)
                    }
                    
                    Divider()
                    
                    DisclosureGroup(isExpanded: $publicKeyExpanded) {
                        if let model = selectedAgent{
                            VStack(alignment: .leading, spacing: 10) {
                                Text(String(model.agentAddress.dropFirst(2))).font(.system(.body, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Text("32-byte public key address represented in hexadecimal.").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.top, 12)
                        }
                    }label:{
                        Label("Public Key (Hex)", systemImage: "number").font(.headline)
                    }
                    
                    Spacer(minLength: 0)
                    HStack{
                        Spacer()
                        
                        Button("Close"){
                            showDetails = false
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                    
                }
                .padding(24)
                .frame(width: 500, height: 360)
                .onAppear{
                    addressExpanded = true
                    publicKeyExpanded = false
                    addressCopied = false
                }
                
            }
        })
        
    }
}
        
private enum SettingsTab: String, CaseIterable, Identifiable{
    case general = "General"
    case identity = "Identity"
    case appearance = "Appearance"
    case about = "About"
    
    var id: String{rawValue}
    var icon: String{
        switch self{
        case .general: return "gearshape"
        case .identity: return "person.crop.circle"
        case .appearance: return "paintpalette"
        case .about: return "info.circle"
        }
    }
}

#Preview { ContentView() }
