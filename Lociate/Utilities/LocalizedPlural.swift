import Foundation

extension String {
    /// Resolves a pluralized entry from the string catalog (US-211).
    ///
    /// A hand-written `"attempt(s)"` cannot be localized at all: Polish and Arabic
    /// have more plural categories than English's two, so the suffix trick produces
    /// wrong grammar in every such language.
    ///
    /// The catalog entry keyed by `key` must declare `variations.plural` — see
    /// `scripts/generate-string-catalog.py`.
    init(localized key: StaticString, count: Int) {
        // `NSLocalizedString`, because only the string it returns still knows its plural
        // forms when `format` chooses one. The `%lld` in them is this count.
        self.init(format: NSLocalizedString("\(key)", comment: ""), locale: .current, count)
    }
}
