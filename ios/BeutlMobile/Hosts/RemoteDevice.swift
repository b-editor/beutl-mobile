import Foundation

/// A device published to the account for remote control, from `GET /api/v3/remote/devices`
/// (see "Published devices" in b-editor/beutl's docs/remote-control/README.md).
struct RemoteDevice: Decodable, Hashable, Sendable, Identifiable {
    enum Role: String, Decodable, Sendable {
        /// A desktop running Beutl, which phones control.
        case host
        /// A phone or tablet.
        case client
    }

    var role: Role
    /// The device's long-term public key: an uncompressed P-256 point in unpadded base64url.
    var key: String
    /// The base64url SHA-256 of the key, which addresses the device on the relay.
    var fingerprint: String
    var name: String
    var platform: String
    var version: String
    var createdAt: Date
    var lastSeenAt: Date

    var id: String { fingerprint }
}

struct RemoteDeviceList: Decodable, Sendable {
    var devices: [RemoteDevice]

    private enum CodingKeys: String, CodingKey { case devices }

    init(devices: [RemoteDevice]) { self.devices = devices }

    /// Skips entries this version cannot read, such as a role added later, instead of failing the whole list.
    init(from decoder: any Decoder) throws {
        var container = try decoder.container(keyedBy: CodingKeys.self).nestedUnkeyedContainer(forKey: .devices)
        var devices: [RemoteDevice] = []
        while !container.isAtEnd {
            if let device = try? container.decode(RemoteDevice.self) {
                devices.append(device)
            } else {
                _ = try container.decode(Skipped.self)
            }
        }
        self.devices = devices
    }

    private struct Skipped: Decodable {}

    /// Beutl Web writes dates with `Date.prototype.toISOString`, which has milliseconds.
    static func decode(_ data: Data) throws -> RemoteDeviceList {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                return date
            }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
        }
        return try decoder.decode(RemoteDeviceList.self, from: data)
    }
}
