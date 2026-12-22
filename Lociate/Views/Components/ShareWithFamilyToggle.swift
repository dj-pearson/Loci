import SwiftUI

struct ShareWithFamilyToggle: View {
    @Binding var isShared: Bool
    let householdName: String

    var body: some View {
        Toggle(isOn: $isShared) {
            HStack(spacing: Space.xs) {
                Image(systemName: "person.2.fill")
                    .foregroundStyle(Palette.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Share with Family"))
                        .font(.body)
                    Text(householdName)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
        }
        .tint(Palette.brand)
        .card()
        .accessibilityLabel(String(localized: "Share this voice note with \(householdName)"))
    }
}
