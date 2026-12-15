import Foundation
import SwiftUI
import WebKit

#if os(macOS)
import AppKit
private typealias PlatformViewRepresentable = NSViewRepresentable
#else
import UIKit
private typealias PlatformViewRepresentable = UIViewRepresentable
#endif

public struct ControlCenterPanel: View {
    public struct Agent {
        let id: UUID
        let name: String
        let status: String
        let address: String
        let ownerLabel: String?
        let balance: Double?
        let sessions: [SessionSummary]
        let currentSessionID: String?
        let activity: [String]
        let html: String?

        public init(id: UUID, name: String, status: String, address: String,
                    ownerLabel: String?, balance: Double?, sessions: [SessionSummary],
                    currentSessionID: String?, activity: [String], html: String?) {
            self.id = id
            self.name = name
            self.status = status
            self.address = address
            self.ownerLabel = ownerLabel
            self.balance = balance
            self.sessions = sessions
            self.currentSessionID = currentSessionID
            self.activity = activity
            self.html = html
        }
    }

    public enum Action {
        case identity
        case qrCode
        case openChat(String)
    }

    private let agent: Agent?
    private let onAction: (Action) -> Void

    public init(agent: Agent?, onAction: @escaping (Action) -> Void) {
        self.agent = agent
        self.onAction = onAction
    }

    public var body: some View {
        let chats = Array(agent?.sessions.prefix(3) ?? [])
        ControlCenterWebView(
            html: document(chats: chats),
            baseURL: agent.flatMap { agent in
                guard agent.html != nil else { return nil }
                // A synthetic origin lets the panel use Web Storage without contacting a host.
                return URL(string: "https://\(agent.id.uuidString.lowercased()).control-center.invalid/")
            },
            allowsNativeActions: agent != nil && agent?.html == nil
        ) { action in
            switch action {
            case "identity": onAction(.identity)
            case "qr": onAction(.qrCode)
            default:
                guard let chat = chats.first(where: { Self.chatAction($0.id) == action }),
                      chat.id != agent?.currentSessionID else { return }
                onAction(.openChat(chat.id))
            }
        }
        .id(agent?.id)
    }

    private func document(chats: [SessionSummary]) -> String {
        if let html = agent?.html {
            return Self.page(withStarterGuidance(html), isAgentHTML: true)
        }

        let overview: String
        if let agent {
            let owner = agent.ownerLabel.map {
                "<p>\(Self.escape($0))</p><small>Chats belong to the key that started them, so other devices and the web app can't see them.</small>"
            } ?? ""
            overview = """
                <dl>
                  <dt>Name</dt><dd>\(Self.escape(agent.name))</dd>
                  <dt>Status</dt><dd>\(Self.escape(agent.status))</dd>
                  <dt>Address</dt><dd><a href="oochat-panel:identity">\(Self.escape(agent.address))</a></dd>
                </dl>
                <a href="oochat-panel:qr">Show QR code</a>
                \(owner)
                """
        } else {
            overview = "<p>No agent selected</p>"
        }

        let chatRows = chats.map { chat in
            let title = Self.escape(chat.title.isEmpty ? "Untitled chat" : chat.title)
            let heading = chat.id == agent?.currentSessionID
                ? "<strong>\(title)</strong> <small>Current</small>"
                : "<a href=\"oochat-panel:\(Self.chatAction(chat.id))\">\(title)</a>"
            let activity = switch chat.activity {
            case .idle: "Idle"
            case .running: "Running"
            case .waiting: "Waiting for you"
            }
            let updated = chat.updatedAt.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? ""
            return "<li>\(heading)<small>\(Self.escape(chat.preview))</small><small>\(Self.escape(activity + updated))</small></li>"
        }.joined()
        let activity = agent?.activity.map { "<li>\(Self.escape($0))</li>" }.joined() ?? ""
        let balance = (agent?.balance ?? 0).formatted(.currency(code: "USD"))

        return Self.page("""
            <main>
              <section class="cc-guide" aria-labelledby="workspace-title">
                \(guidance)
              </section>
              <section class="overview"><h2>Agent overview</h2>\(overview)</section>
              <section><h2>Balance</h2><p>\(Self.escape(balance))</p></section>
              <section><h2>Chat History</h2>
                \(chatRows.isEmpty ? "<p>Your recent chats with this agent appear here.</p>" : "<ul>\(chatRows)</ul>")
              </section>
              <section><h2>Recent Agent Activity</h2>
                \(activity.isEmpty ? "<p>Connection and task updates appear here.</p>" : "<ul>\(activity)</ul>")
              </section>
            </main>
            """)
    }

    private var guidance: String {
        """
        <style>
          .cc-guide { padding: 0 0 20px; border: 0; }
          .cc-guide.card { padding: 16px; }
          .cc-guide #workspace-title { margin: 0 0 6px; font-size: 20px; line-height: 1.2; letter-spacing: -0.025em; }
          .cc-guide p { margin: 0; }
          .cc-guide ul { display: grid; gap: 8px; list-style: none; margin: 16px 0 0; padding: 0; }
          .cc-guide li {
            display: grid; gap: 4px; margin: 0; padding: 10px 12px; border-radius: 10px;
            border: 1px solid color-mix(in srgb, currentColor 16%, transparent);
            background: color-mix(in srgb, currentColor 5%, transparent);
          }
          .cc-guide strong { font-size: 13px; }
          .cc-guide li span { font-size: 12px; color: var(--cc-muted, GrayText); line-height: 1.45; }
        </style>
        <h2 id="workspace-title">Customize your Control Center</h2>
        <p>\(agent == nil
            ? "Select an agent, then ask it in chat what you’d like to add here."
            : "Ask your agent in chat to add something to this panel.")</p>
        <ul aria-label="Example prompts">
          <li><strong>Add a button</strong><span>“Add a button that opens Google.”</span></li>
          <li><strong>Start a memo</strong><span>“Add a memo list where I can add and delete entries.”</span></li>
          <li><strong>Track tasks</strong><span>“Show my current tasks and their status.”</span></li>
          <li><strong>Remove a button</strong><span>“Remove the Open Google button.”</span></li>
          <li><strong>Restore the default</strong><span>“Restore the Control Center to its default layout.”</span></li>
        </ul>
        """
    }

    private func withStarterGuidance(_ html: String) -> String {
        // Older ConnectOnion hosts send the built-in starter as ordinary HTML.
        // Replace only its stock Workspace copy and keep the rest of the snapshot.
        let starterWorkspace = """
        <section class="card card-pad" aria-labelledby="workspace-title">
                <h2 class="section-title" id="workspace-title">Workspace</h2>
                <div class="now"><div><strong>Use Chat for live status</strong><p>Current tasks, approvals, and results stay in the conversation.</p></div></div>
              </section>
        """
        guard html.contains("<header class=\"masthead\">"),
              html.contains("<details class=\"card capabilities\">"),
              let workspace = html.range(of: starterWorkspace) else { return html }
        return html.replacingCharacters(in: workspace, with: """
            <section class="card cc-guide" aria-labelledby="workspace-title">
              \(guidance)
            </section>
            """)
    }

    private static func page(_ body: String, isAgentHTML: Bool = false) -> String {
        let defaultStyles = """
          <style>
            :root { color-scheme: light dark; font: 13px/1.5 system-ui, sans-serif; }
            body { margin: 0; color: CanvasText; background: Canvas; }
            main { padding: 24px; overflow-wrap: anywhere; }
            h2 { font-size: 14px; margin: 0 0 8px; }
            p, dl, ul { margin: 0; }
            p, small { color: GrayText; }
            section { padding: 16px 0; border-bottom: 1px solid color-mix(in srgb, CanvasText 16%, transparent); }
            section:last-child { border-bottom: 0; }
            .overview { background: color-mix(in srgb, Canvas 88%, seagreen); padding: 16px; border-radius: 8px; border: 0; }
            dl { margin-bottom: 8px; }
            dt { font-weight: 600; }
            dd { margin: 0 0 4px; }
            ul { padding: 0; list-style: none; }
            li + li { margin-top: 8px; }
            li small { display: block; }
            a { color: LinkText; }
          </style>
        """
        let scripts = isAgentHTML ? "script-src 'unsafe-inline';" : ""
        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <meta http-equiv="Content-Security-Policy"
                content="default-src 'none'; \(scripts) style-src 'unsafe-inline'; img-src data:; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
          <title>Control Center</title>
          <style>iframe, frame, object, embed { display: none !important; }</style>
          \(isAgentHTML ? "" : defaultStyles)
        </head>
        <body>\(body)</body>
        </html>
        """
    }

    private static func chatAction(_ id: String) -> String {
        "chat-" + Data(id.utf8).base64EncodedString()
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private struct ControlCenterWebView: PlatformViewRepresentable {
    @Environment(\.openURL) private var openURL

    let html: String
    let baseURL: URL?
    let allowsNativeActions: Bool
    let onAction: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }

    func updateNSView(_ view: WKWebView, context: Context) {
        updateWebView(view, coordinator: context.coordinator)
    }
    #else
    func makeUIView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }

    func updateUIView(_ view: WKWebView, context: Context) {
        updateWebView(view, coordinator: context.coordinator)
    }
    #endif

    private func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.navigationDelegate = coordinator
        view.uiDelegate = coordinator
        return view
    }

    private func updateWebView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.onAction = allowsNativeActions ? onAction : nil
        coordinator.openExternalURL = { openURL($0) }
        guard coordinator.loadedHTML != html || coordinator.baseURL != baseURL else { return }
        coordinator.loadedHTML = html
        coordinator.baseURL = baseURL
        coordinator.isLoadingDocument = true
        view.loadHTMLString(html, baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedHTML: String?
        var baseURL: URL?
        var isLoadingDocument = false
        var onAction: ((String) -> Void)?
        var openExternalURL: ((URL) -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if isLoadingDocument,
               action.navigationType == .other,
               action.targetFrame?.isMainFrame == true,
               url == (baseURL ?? URL(string: "about:blank")) {
                isLoadingDocument = false
                return .allow
            }

            guard action.sourceFrame.isMainFrame, let url else { return .cancel }

            if action.navigationType == .linkActivated, url.scheme == "oochat-panel" {
                onAction?(String(url.absoluteString.dropFirst("oochat-panel:".count)))
            } else if action.navigationType == .linkActivated || action.targetFrame == nil {
                openWebLink(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // WebKit delivers some user-initiated window.open calls directly here.
            if action.sourceFrame.isMainFrame, action.targetFrame == nil,
               let url = action.request.url {
                openWebLink(url)
            }
            return nil
        }

        private func openWebLink(_ url: URL) {
            guard url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty else { return }
            openExternalURL?(url)
        }
    }
}
