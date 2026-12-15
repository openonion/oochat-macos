import Foundation

public enum ControlCenterSnapshot {
    /// Applies a snapshot to the current document. Null or blank HTML restores the built-in panel.
    public static func html(from frame: AgentFrame, keeping current: String?) -> String? {
        guard let value = frame.fields["html"] else { return current }
        if case .null = value { return nil }
        guard let html = value.stringValue, html.utf8.count <= 256 * 1024 else { return current }
        return html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : html
    }
}
