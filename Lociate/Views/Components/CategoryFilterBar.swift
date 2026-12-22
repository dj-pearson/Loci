import SwiftUI

/// Chooses which notes the map and the list show.
struct CategoryFilterBar: View {
    @Binding var selectedCategories: Set<LocusCategory>
    var lociCounts: [LocusCategory: Int] = [:]
    /// Nil hides the choice of whose notes to show.
    var authors: Binding<AuthorFilter>?
    /// Space before the first chip and after the last.
    var inset: CGFloat = Space.md

    private var showsAll: Bool {
        selectedCategories.count == LocusCategory.allCases.count
    }

    var body: some View {
        // One line at every text size: it lies on the map, which has to stay in sight.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                if let authors {
                    authorMenu(authors)

                    // Whose notes, then which categories.
                    Capsule()
                        .fill(Palette.line)
                        .frame(width: 1.5, height: 24)
                        .accessibilityHidden(true)
                }

                CategoryChip(title: String(localized: "All"), isSelected: showsAll) {
                    selectedCategories = Set(LocusCategory.allCases)
                }

                ForEach(LocusCategory.allCases) { category in
                    CategoryChip(
                        category,
                        count: lociCounts[category],
                        isSelected: !showsAll && selectedCategories.contains(category)
                    ) {
                        selectedCategories = LocusCategory.filter(selectedCategories, afterTapping: category)
                    }
                }
            }
            .padding(.horizontal, inset)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Filter"))
    }

    /// A menu, so that it does not look like one more category that is switched on.
    private func authorMenu(_ authors: Binding<AuthorFilter>) -> some View {
        Menu {
            Picker(String(localized: "Whose Notes"), selection: authors) {
                ForEach(AuthorFilter.allCases) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }
        } label: {
            ChipLabel(
                title: authors.wrappedValue.displayName,
                systemImage: "person.2.fill",
                isSelected: authors.wrappedValue != .everyone,
                opensMenu: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Whose Notes"))
        .accessibilityValue(authors.wrappedValue.displayName)
    }
}

extension LocusCategory {
    /// The first tap narrows the view to one category, further taps add or remove some,
    /// and removing the last one shows everything again.
    static func filter(_ selected: Set<LocusCategory>, afterTapping category: LocusCategory) -> Set<LocusCategory> {
        let all = Set(allCases)
        guard selected != all else { return [category] }
        let changed = selected.symmetricDifference([category])
        return changed.isEmpty ? all : changed
    }
}

#Preview {
    CategoryFilterBar(
        selectedCategories: .constant([.food, .travel, .home]),
        lociCounts: [.food: 5, .travel: 2, .home: 8, .parking: 1]
    )
    .background(Palette.paper)
}
