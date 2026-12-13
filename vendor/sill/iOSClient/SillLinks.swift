import Foundation

/// App Store destination for update notices when a build supplies one.
enum SillLinks {
    static let appStoreText = "APP_STORE_URL_PLACEHOLDER"

    /// DEBUG accepts an HTTPS URL from the existing screenshot fixture argument.
    static var appStore: URL? {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "SillAppStoreURL"), let url = https(override) { return url }
        #endif
        return https(appStoreText)
    }

    private static func https(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
