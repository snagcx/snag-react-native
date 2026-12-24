import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// What a Snag push carries in its `snag` payload key.
public struct SnagNotification: Equatable, Sendable {
    public enum Kind: String, Sendable { case reply, workflow, broadcast, test, unknown }
    public let kind: Kind
    public let deliveryId: String?
    /// For `.reply`: the conversation to open.
    public let conversationId: String?
    public let messageId: String?
    /// Deep link configured on the message, if any.
    public let link: URL?
    public let sourceId: String?

    /// Returns nil when the notification isn't from Snag.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let snag = userInfo["snag"] as? [String: Any] else { return nil }
        kind = Kind(rawValue: snag["type"] as? String ?? "") ?? .unknown
        deliveryId = snag["delivery_id"] as? String
        conversationId = snag["conversation_id"] as? String
        messageId = snag["message_id"] as? String
        link = (snag["link"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        sourceId = snag["source_id"] as? String
    }
}

enum PushEnvironment {
    /// APNs sandbox for simulator and development-signed builds; production for TestFlight/App Store
    /// (which ship without an embedded provisioning profile containing `aps-environment = development`).
    static func isSandbox() -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let ents = DeviceInfo.provisioningProfile()?["Entitlements"] as? [String: Any] else { return false }
        return (ents["aps-environment"] as? String) == "development"
        #endif
    }

    static func hex(_ token: Data) -> String { token.map { String(format: "%02x", $0) }.joined() }
}
