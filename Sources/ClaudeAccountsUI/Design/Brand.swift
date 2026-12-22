import Foundation

/// The product name, as the interface shows it. `scripts/bundle.sh` names the app bundle to match.
public enum Brand {
    public static let productName = "Claudock"
    /// The version of the running bundle, which `scripts/bundle.sh` takes from the `VERSION` file. A bare build, with
    /// no bundle, says "dev".
    public static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }
    /// The About line in Settings.
    public static var aboutLine: String { "\(productName) \(version). Not made by Anthropic." }
}
