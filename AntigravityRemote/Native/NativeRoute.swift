import Foundation

struct NativeRoute: Codable, Equatable {
    var instance: String?
    var conversation: String?
    var reload = false
    var externalURL: URL?

    static func parse(_ url: URL, settings: AppSettings) throws -> NativeRoute {
        let parsed = try DeepLinkRouter.parse(url, base: settings.baseURL, template: settings.conversationTemplate)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let instance = query.first { $0.name == "instance" }?.value
        guard instance?.isEmpty != true, (instance?.count ?? 0) <= 512 else { throw RouteError.invalidLink }
        switch parsed {
        case .reload: return NativeRoute(instance: instance, reload: true)
        case .open(let target, let reload, let conversation):
            var route = NativeRoute(instance: instance, conversation: conversation, reload: reload)
            if let target, conversation == nil {
                let path = target.path.split(separator: "/").map(String.init)
                if RemoteService.accepts(target), path.count == 2, path[0] == "r" {
                    if let instance, instance != path[1] { throw RouteError.invalidLink }
                    route.instance = path[1]
                } else if !RemoteService.accepts(target) || !target.path.isEmpty && target.path != "/" {
                    route.externalURL = target
                }
            }
            return route
        }
    }
}
