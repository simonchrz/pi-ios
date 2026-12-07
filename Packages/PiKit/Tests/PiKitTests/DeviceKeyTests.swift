import CryptoKit
import Foundation
import Testing
@testable import PiKit

@Suite struct DeviceKeyTests {
    @Test func signsChallengeWithContext() throws {
        let key = DeviceKey()
        let nonce = Data((0..<32).map { UInt8($0) })
        let signature = try key.signChallenge(nonce)
        var signed = Data("pirc-auth-v1alpha1".utf8)
        signed.append(0)
        signed.append(nonce)
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: key.publicKey)
        #expect(pub.isValidSignature(signature, for: signed))
        #expect(!pub.isValidSignature(signature, for: nonce))
    }

    @Test func roundTripsRawKey() throws {
        let key = DeviceKey()
        let again = try DeviceKey(rawRepresentation: key.rawRepresentation)
        #expect(again.publicKey == key.publicKey)
        #expect(key.publicKey.count == 32)
        #expect(!key.publicKeyText.contains("="))
    }
}
