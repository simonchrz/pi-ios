import Foundation

/// Ein Rechner, der auf die Freigabe durch den Betreiber wartet.
public struct PendingHostInfo: Identifiable, Equatable, Sendable {
    public let publicKey: Data
    public var id: Data { publicKey }
    public let label: String
    public let software: String
    /// Adresse, von der er sich angemeldet hat.
    public let remote: String
    public let firstSeen: Date?
}

/// Welches Gerät eine Rolle beim Relay hat.
public enum RelayRole: Equatable, Hashable, Sendable {
    case host
    case client
}

/// Ein beim Relay registriertes Gerät.
public struct RegisteredDeviceInfo: Identifiable, Equatable, Sendable {
    public let publicKey: Data
    public var id: Data { publicKey }
    public let role: RelayRole
    public let label: String
    public let addedAt: Date?
    public let online: Bool
}