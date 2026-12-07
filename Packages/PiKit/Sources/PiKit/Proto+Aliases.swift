import Foundation
import PiProto
import SwiftProtobuf

// Kurze Namen für die erzeugten Protokoll-Typen (Proto/pirc/v1alpha1).
typealias Frame = Pirc_V1alpha1_Frame
typealias SessionRef = Pirc_V1alpha1_SessionRef
typealias SessionEntry = Pirc_V1alpha1_SessionEntry
typealias SessionMessage = Pirc_V1alpha1_SessionMessage
typealias SessionEvent = Pirc_V1alpha1_SessionEvent
typealias SessionAnnouncement = Pirc_V1alpha1_SessionAnnouncement
typealias ConversationItem = Pirc_V1alpha1_ConversationItem
typealias History = Pirc_V1alpha1_History
typealias ProtoError = Pirc_V1alpha1_Error
public typealias ErrorCode = Pirc_V1alpha1_ErrorCode

extension Pirc_V1alpha1_ProtocolVersion {
    /// PROTOCOL_VERSION_V1ALPHA1. Über den Zahlenwert, damit der Code nicht
    /// vom Namen abhängt, den protoc-gen-swift dem Fall gibt.
    static let current = Pirc_V1alpha1_ProtocolVersion(rawValue: 1)!
}

extension SessionRef {
    /// Dieselbe pi-Instanz, egal welche Session sie gerade hat.
    func sameProcess(as other: SessionRef) -> Bool {
        hostKey == other.hostKey && instanceID == other.instanceID
    }

    func sameSession(as other: SessionRef) -> Bool {
        sameProcess(as: other) && sessionID == other.sessionID
    }
}

extension SessionMessage {
    /// Die request_id einer Antwort, aus dem Body oder dem Feld daneben.
    var answeredRequestID: String {
        switch body {
        case .history(let v): return v.requestID
        case .accepted(let v): return v.requestID
        case .error(let v): return v.requestID.isEmpty ? requestID : v.requestID
        case .models(let v): return v.requestID
        case .stats(let v): return v.requestID
        case .commands(let v): return v.requestID
        case .pastSessions(let v): return v.requestID
        case .tree(let v): return v.requestID
        default: return requestID
        }
    }
}

extension Google_Protobuf_Timestamp {
    var dateOrNil: Date? { seconds == 0 && nanos == 0 ? nil : date }
}
