import SwiftUI

/// The licenses of the open source software and the typeface in the app.
struct AcknowledgementsView: View {
    struct License: Identifiable {
        let name: String
        let text: String

        var id: String { name }
    }

    @State private var licenses: [License] = []

    var body: some View {
        PaperForm {
            ForEach(licenses) { license in
                DisclosureGroup(license.name) {
                    Text(license.text)
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                        .textSelection(.enabled)
                }
                .foregroundStyle(Palette.ink)
            }
        }
        .navigationTitle(String(localized: "Open Source Licenses"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            licenses = Self.licenses()
        }
    }

    /// One text file per package, named after it. Xcode puts them at the top of the bundle. The project generator fails if a package
    /// has none.
    static func licenses() -> [License] {
        let files = Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? []
        return files
            .compactMap { file in
                (try? String(contentsOf: file, encoding: .utf8)).map {
                    License(name: file.deletingPathExtension().lastPathComponent, text: $0)
                }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

#Preview {
    NavigationStack {
        AcknowledgementsView()
    }
}
