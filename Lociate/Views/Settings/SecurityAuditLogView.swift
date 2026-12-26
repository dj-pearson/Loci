import SwiftData
import SwiftUI

/// US-149: Settings > Security audit log view for transparency.
/// Shows recent authentication events so users can detect unauthorized access.
struct SecurityAuditLogView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var entries: [AuditLogEntry] = []

    var body: some View {
        PaperForm {
            ForEach(entries, id: \.id) { entry in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName(for: entry.eventType))
                            .font(.body)

                        Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)

                        Text(entry.deviceInfo)
                            .font(.footnote)
                            .foregroundStyle(Palette.inkSecondary)
                    }
                } icon: {
                    Image(systemName: iconName(for: entry.eventType))
                        .foregroundStyle(isFailure(entry.eventType) ? Palette.signal : Palette.brand)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .overlay {
            if entries.isEmpty {
                EmptyStateView(
                    systemImage: "checkmark.shield",
                    title: String(localized: "No Security Events"),
                    subtitle: String(localized: "Authentication events will appear here.")
                )
            }
        }
        .navigationTitle(String(localized: "Security Log"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            entries = SecurityAuditLogger.shared.recentEntries(modelContext: modelContext)
        }
    }

    // MARK: - Display Helpers

    private func displayName(for eventType: String) -> String {
        switch eventType {
        case "sign_in_success": return String(localized: "Signed in")
        case "sign_in_failure": return String(localized: "Failed sign-in attempt")
        case "sign_up": return String(localized: "Account created")
        case "sign_out": return String(localized: "Signed out")
        case "password_reset_request": return String(localized: "Password reset requested")
        case "session_expired": return String(localized: "Session expired")
        case "account_deleted": return String(localized: "Account deleted")
        case "biometric_unlock": return String(localized: "Biometric unlock")
        case "biometric_failure": return String(localized: "Biometric unlock failed")
        default: return eventType
        }
    }

    private func iconName(for eventType: String) -> String {
        switch eventType {
        case "sign_in_success": return "person.badge.shield.checkmark"
        case "sign_in_failure": return "exclamationmark.shield"
        case "sign_up": return "person.badge.plus"
        case "sign_out": return "rectangle.portrait.and.arrow.right"
        case "password_reset_request": return "key.horizontal"
        case "session_expired": return "clock.badge.exclamationmark"
        case "account_deleted": return "person.badge.minus"
        case "biometric_unlock": return "faceid"
        case "biometric_failure": return "faceid"
        default: return "shield"
        }
    }

    private func isFailure(_ eventType: String) -> Bool {
        eventType.hasSuffix("_failure")
    }
}
