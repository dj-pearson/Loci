import SwiftUI

/// Displays password strength indicator with colored bar and requirement checklist. (US-144)
struct PasswordStrengthView: View {
    let password: String

    private var validation: (strength: PasswordValidator.Strength, requirements: PasswordValidator.Requirements) {
        PasswordValidator.validate(password)
    }

    var body: some View {
        let (strength, requirements) = validation

        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xxs) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(index <= strength.rawValue ? color(of: strength) : Palette.line)
                        .frame(height: 4)
                }
                Text(strength.label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.leading, Space.xxs)
            }

            // Requirement checklist
            VStack(alignment: .leading, spacing: 4) {
                requirementRow(String(localized: "8+ characters"), met: requirements.hasMinLength)
                requirementRow(String(localized: "Uppercase letter"), met: requirements.hasUppercase)
                requirementRow(String(localized: "Lowercase letter"), met: requirements.hasLowercase)
                requirementRow(String(localized: "Number"), met: requirements.hasDigit)
                requirementRow(String(localized: "Special character"), met: requirements.hasSpecialChar)
                if !requirements.isNotCommon && password.count >= 4 {
                    requirementRow(String(localized: "Not a common password"), met: false)
                }
            }
        }
    }

    private func requirementRow(_ text: String, met: Bool) -> some View {
        Label {
            Text(text)
                .foregroundStyle(met ? Palette.ink : Palette.inkSecondary)
        } icon: {
            Image(systemName: met ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(met ? Palette.success : Palette.inkSecondary)
        }
        .font(.footnote)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue(met ? String(localized: "Done") : String(localized: "Missing"))
    }

    private func color(of strength: PasswordValidator.Strength) -> Color {
        switch strength {
        case .weak: Palette.signal
        case .fair, .good: Palette.caution
        case .strong: Palette.success
        }
    }
}
