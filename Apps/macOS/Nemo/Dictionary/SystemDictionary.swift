import CoreServices
import Foundation
import NemoCore

/// The macOS dictionaries (New Oxford American, Thesaurus and any the user enabled in Dictionary.app), offline.
struct SystemDictionary: DefinitionProvider {
    func definition(for term: String) -> String? {
        let range = CFRange(location: 0, length: term.utf16.count)
        guard range.length > 0,
              let text = DCSCopyTextDefinition(nil, term as CFString, range)?.takeRetainedValue() else { return nil }
        return text as String
    }
}
