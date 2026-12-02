import SwiftUI

@main
struct AntigravityRemoteApp: App {
    @StateObject private var session: SessionStore

    init() {
        _session = StateObject(wrappedValue: SessionStore(auth: AuthSessionManager()))
    }

    var body: some Scene {
        WindowGroup {
            NativeClientView(store: session, auth: session.auth)
                .tint(AGTheme.action)
                .onOpenURL { session.receive($0) }
        }
    }
}
