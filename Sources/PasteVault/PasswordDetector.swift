import AppKit

final class PasswordDetector {
    private let accessibilityMonitor: AccessibilityMonitor
    private let settingsStore: SettingsStore

    /// Patterns that look like an actual secret, not text that merely mentions
    /// one. Plain words such as "password" or "token", or a 6-digit number
    /// inside a longer text (zip codes, order numbers), are no longer enough.
    private let sensitivePatterns: [NSRegularExpression] = [
        // The whole clipboard is a 6–8 digit code (OTP / 2FA). Shorter numbers
        // such as years are still saved.
        #"\A\s*\d{6,8}\s*\z"#,
        // key = value / key: value assignments of a secret.
        #"(?i)\b(password|passwd|pwd|passcode|secret|client[_-]?secret|token|access[_-]?token|api[_-]?key)\b\s*[:=]\s*["']?[^\s"']{4,}"#,
        // Authorization headers.
        #"(?i)\bbearer\s+[a-z0-9._~+/=-]{16,}"#,
        // PEM private keys.
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        // Well-known token formats.
        #"\bgh[pousr]_[A-Za-z0-9]{36,}\b"#,          // GitHub
        #"\bgithub_pat_[A-Za-z0-9_]{40,}\b"#,         // GitHub fine-grained
        #"\bsk-[A-Za-z0-9_-]{20,}"#,                  // OpenAI / Anthropic-style
        #"\b(AKIA|ASIA)[0-9A-Z]{16}\b"#,              // AWS access key ID
        #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#,           // Slack
        #"\bAIza[0-9A-Za-z_-]{35}\b"#,                // Google API key
        #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"# // JWT
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    init(accessibilityMonitor: AccessibilityMonitor, settingsStore: SettingsStore) {
        self.accessibilityMonitor = accessibilityMonitor
        self.settingsStore = settingsStore
    }

    func shouldIgnoreClipboard(content: String, sourceApp: String, pasteboardTypes: [NSPasteboard.PasteboardType]) -> Bool {
        if pasteboardTypes.contains(where: { $0.rawValue == "org.nspasteboard.ConcealedType" }) {
            return true
        }
        if accessibilityMonitor.focusedElementKind() == .secureTextField {
            return true
        }
        let excludedApps = settingsStore.settings.excludedApps
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if excludedApps.contains(where: { sourceApp.localizedCaseInsensitiveContains($0) }) {
            return true
        }
        let range = NSRange(content.startIndex..., in: content)
        return sensitivePatterns.contains { $0.firstMatch(in: content, range: range) != nil }
    }
}
