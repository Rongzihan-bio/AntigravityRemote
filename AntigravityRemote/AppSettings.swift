import SwiftUI

final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    @Published var baseURLString: String {
        didSet { defaults.set(baseURLString, forKey: "baseURL") }
    }
    @Published var conversationTemplate: String {
        didSet { defaults.set(conversationTemplate, forKey: "conversationTemplate") }
    }
    @Published var showsFloatingButton: Bool {
        didSet { defaults.set(showsFloatingButton, forKey: "showsFloatingButton") }
    }

    var baseURL: URL { (try? DeepLinkRouter.webURL(baseURLString)) ?? DeepLinkRouter.defaultURL }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        baseURLString = defaults.string(forKey: "baseURL") ?? DeepLinkRouter.defaultURL.absoluteString
        conversationTemplate = defaults.string(forKey: "conversationTemplate") ?? ""
        showsFloatingButton = defaults.bool(forKey: "showsFloatingButton")
    }
}
