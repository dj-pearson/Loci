import SwiftUI

/// Chooses which notes the map and the list show.
struct CategoryFilterBar: View {
    @Binding var selectedCategories: Set<LocusCategory>
    var lociCounts: [LocusCategory: Int] = [:]
    /// Nil hides the family filter.
    var showFamilyLoci: Binding<Bool>?
    /// Space before the first chip and after the last.
    var inset: CGFloat = Space.md

    private var showsAll: Bool {
        selectedCategories.count == LocusCategory.allCases.count
    }

    var body: some View {
        // One line at every text size: it lies on the map, which has to stay in sight.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                CategoryChip(title: String(localized: "All"), isSelected: showsAll) {
                    selectedCategories = Set(LocusCategory.allCases)
                }

                if let showFamilyLoci {
                    CategoryChip(
                        title: String(localized: "Family"),
                        systemImage: "person.2.fill",
                        isSelected: showFamilyLoci.wrappedValue
                    ) {
                        showFamilyLoci.wrappedValue.toggle()
                    }

                    // Adds shared notes. The others choose between categories.
                    Capsule()
                        .fill(Palette.line)
                        .frame(width: 1.5, height: 24)
                        .accessibilityHidden(true)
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
