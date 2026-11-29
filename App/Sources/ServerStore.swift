import KingletKit
import Foundation
import Observation

/// The configured Electrum server, persisted in UserDefaults. Holds only the URL and the
/// CA certificate, both public; nothing secret is stored here.
@Observable
final class ServerStore {
    private static let key = "server.config"

    var config: ServerConfig? {
        didSet { save() }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            config = try? JSONDecoder().decode(ServerConfig.self, from: data)
        }
    }

    #if DEBUG
    /// Previews: a server that is not read from UserDefaults.
    init(preview config: ServerConfig?) {
        self.config = config
    }
    #endif

    private func save() {
        if let config, let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
    }
}
