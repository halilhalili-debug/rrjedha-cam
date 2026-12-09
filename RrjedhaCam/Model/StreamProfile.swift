import Foundation
import Security

/// Platformat me URL të paracaktuar. URL-të mund të ndryshohen lirisht nga përdoruesi.
enum StreamPlatform: String, Codable, CaseIterable, Identifiable {
    case custom
    case youtube
    case youtubeRTMPS
    case facebook
    case twitch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: return "Server personal"
        case .youtube: return "YouTube (RTMP)"
        case .youtubeRTMPS: return "YouTube (RTMPS)"
        case .facebook: return "Facebook (RTMPS)"
        case .twitch: return "Twitch"
        }
    }

    var defaultURL: String {
        switch self {
        case .custom: return "rtmp://192.168.1.10:1935/live"
        case .youtube: return "rtmp://a.rtmp.youtube.com/live2"
        case .youtubeRTMPS: return "rtmps://a.rtmps.youtube.com:443/live2"
        case .facebook: return "rtmps://live-api-s.facebook.com:443/rtmp/"
        case .twitch: return "rtmp://live.twitch.tv/app"
        }
    }

    var keyHint: String {
        switch self {
        case .custom: return "p.sh. test (ose lëre bosh nëse është në URL)"
        case .youtube, .youtubeRTMPS: return "YouTube Studio → Transmeto drejtpërdrejt → Çelësi"
        case .facebook: return "Live Producer → Çelësi i transmetimit"
        case .twitch: return "Creator Dashboard → Settings → Stream → Primary Stream Key"
        }
    }

    var symbol: String {
        switch self {
        case .custom: return "server.rack"
        case .youtube, .youtubeRTMPS: return "play.rectangle"
        case .facebook: return "person.2"
        case .twitch: return "gamecontroller"
        }
    }
}

/// Një destinacion i ruajtur. Çelësi i stream-it ruhet në Keychain, jo në UserDefaults.
struct StreamProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var platform: StreamPlatform
    var url: String
    var streamKey: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, platform, url
    }

    init(name: String, platform: StreamPlatform, url: String? = nil, streamKey: String = "") {
        self.name = name
        self.platform = platform
        self.url = url ?? platform.defaultURL
        self.streamKey = streamKey
    }

    var maskedKey: String {
        guard !streamKey.isEmpty else { return "pa çelës" }
        return String(repeating: "•", count: min(streamKey.count, 8))
    }
}

/// Ruajtja e profileve (UserDefaults) dhe e çelësave (Keychain).
enum ProfileStore {
    private static let profilesKey = "rrjedha.profiles.v1"
    private static let activeKey = "rrjedha.activeProfile.v1"

    static func load() -> [StreamProfile] {
        guard let data = UserDefaults.standard.data(forKey: profilesKey),
              var profiles = try? JSONDecoder().decode([StreamProfile].self, from: data) else {
            return []
        }
        for index in profiles.indices {
            profiles[index].streamKey = Keychain.read(account: profiles[index].id.uuidString) ?? ""
        }
        return profiles
    }

    static func save(_ profiles: [StreamProfile]) {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: profilesKey)
        }
        for profile in profiles {
            if profile.streamKey.isEmpty {
                Keychain.delete(account: profile.id.uuidString)
            } else {
                Keychain.write(profile.streamKey, account: profile.id.uuidString)
            }
        }
    }

    static func deleteKey(for profile: StreamProfile) {
        Keychain.delete(account: profile.id.uuidString)
    }

    static func loadActiveID() -> UUID? {
        UserDefaults.standard.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
    }

    static func saveActiveID(_ id: UUID?) {
        UserDefaults.standard.set(id?.uuidString, forKey: activeKey)
    }
}

enum Keychain {
    private static let service = "rrjedha.cam.streamkeys"

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func write(_ value: String, account: String) {
        if read(account: account) == value { return }
        SecItemDelete(baseQuery(account) as CFDictionary)
        var query = baseQuery(account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }
}
