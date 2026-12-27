import SwiftUI

extension SubscriptionTier {
    var displayName: String {
        switch self {
        case .free: String(localized: "Free")
        case .premium: String(localized: "Premium")
        case .family: String(localized: "Family")
        }
    }

    var systemImageName: String {
        switch self {
        case .free: "mappin"
        case .premium: "star.fill"
        case .family: "person.2.fill"
        }
    }
}

/// Who is signed in, or what the plan is: a sign with a name and a line below it.
struct IdentityRow: View {
    let title: String
    let subtitle: String
    let icon: Icon

    enum Icon {
        case letter(String)
        case symbol(String)
    }

    @ScaledMetric(relativeTo: .title2) private var side: CGFloat = 52

    var body: some View {
        HStack(spacing: Space.sm) {
            Group {
                switch icon {
                case .letter(let letter): Text(letter).font(.screenTitle)
                case .symbol(let name): Image(systemName: name).font(.title3.weight(.semibold))
                }
            }
            .foregroundStyle(Palette.onBrand)
            .frame(width: min(side, 76), height: min(side, 76))
            .background(Palette.brand, in: Circle())
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.sectionTitle)
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .padding(.vertical, Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    PaperForm {
        IdentityRow(title: "Sam Rivera", subtitle: "Family", icon: .letter("S"))
        IdentityRow(title: "Premium", subtitle: "Your plan", icon: .symbol("star.fill"))
    }
}
