import Foundation

/// Single source of truth for product identity, shared by macOS and (later) iOS targets.
public enum AppIdentity {
    public static let name = "Nemo"
    public static let bundleIdentifier = "com.baral-labs.nemo"
    public static let urlScheme = "nemo"
    public static let companyName = "Baral Labs"
    public static let websiteURL = URL(string: "https://baral-labs.com")!
    public static let nemoPageURL = URL(string: "https://baral-labs.com/nemo/")!
    public static let repositoryURL = URL(string: "https://github.com/Baral-Labs/Nemo")!

    /// The identity the app shipped under before it was renamed to Nemo. Its data is migrated on first
    /// launch, and its URL scheme still opens links.
    public enum Legacy {
        public static let name = "SuperSpot"
        public static let bundleIdentifier = "com.vktt.superspot"
        public static let urlScheme = "superspot"
    }

    /// URL schemes the app answers to: the current one first, then the legacy one.
    public static let urlSchemes = [urlScheme, Legacy.urlScheme]
}
