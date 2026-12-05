import Foundation

/// How Songbird identifies itself to Jellyfin. The device id is stable per install so each
/// iPhone shows up as one device in Jellyfin's dashboard.
public struct ClientIdentity: Sendable, Hashable {
    public let client: String
    public let version: String
    public let deviceName: String
    public let deviceId: String

    public init(client: String = "Songbird", version: String, deviceName: String, deviceId: String) {
        self.client = client
        self.version = version
        self.deviceName = deviceName
        self.deviceId = deviceId
    }

    /// The `Authorization: MediaBrowser …` value Jellyfin expects, with or without a token.
    public func authorizationHeader(token: String?) -> String {
        var fields = [
            "Client=\"\(Self.escape(client))\"",
            "Device=\"\(Self.escape(deviceName))\"",
            "DeviceId=\"\(Self.escape(deviceId))\"",
            "Version=\"\(Self.escape(version))\"",
        ]
        if let token {
            fields.append("Token=\"\(Self.escape(token))\"")
        }
        return "MediaBrowser " + fields.joined(separator: ", ")
    }

    /// Reads or creates the per-install device id.
    public static func persistentDeviceId(defaults: UserDefaults = .standard) -> String {
        let key = "songbird.deviceId"
        if let existing = defaults.string(forKey: key) {
            return existing
        }
        let created = UUID().uuidString
        defaults.set(created, forKey: key)
        return created
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'")
    }
}
