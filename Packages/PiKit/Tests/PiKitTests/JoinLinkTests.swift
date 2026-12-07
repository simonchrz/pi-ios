import Foundation
import Testing
@testable import PiKit

@Suite struct JoinLinkTests {
    @Test func parsesLinkFromAddClient() throws {
        // Format wie relay/cmd/pirc-relay/join_test.go
        let link = try #require(JoinLink(link: "pirc://join?relay=ws%3A%2F%2F192.168.178.69%3A8443&token=nSJMEJNmt3KtAbaQHA2z4Q"))
        #expect(link.relay.absoluteString == "ws://192.168.178.69:8443/v1alpha1")
        #expect(link.token == "nSJMEJNmt3KtAbaQHA2z4Q")
    }

    @Test func keepsExplicitPath() throws {
        let link = try #require(JoinLink(link: "pirc://join?relay=wss%3A%2F%2Frelay.example%3A8443%2Fv1alpha1&token=a-b_c"))
        #expect(link.relay.absoluteString == "wss://relay.example:8443/v1alpha1")
    }

    @Test func decodesEscapedToken() throws {
        let link = try #require(JoinLink(link: " pirc://join?relay=ws%3A%2F%2Fhost&token=x%2By%2Fz%3D \n"))
        #expect(link.token == "x+y/z=")
    }

    @Test func rejectsOtherLinks() {
        #expect(JoinLink(link: "https://example.org/?relay=ws://x&token=t") == nil)
        #expect(JoinLink(link: "pirc://join?relay=ws%3A%2F%2Fhost") == nil)
        #expect(JoinLink(link: "pirc://join?relay=http%3A%2F%2Fhost&token=t") == nil)
    }

    @Test func normalizesAddresses() {
        #expect(RelayAddress.normalize("192.168.178.69:8443")?.absoluteString == "ws://192.168.178.69:8443/v1alpha1")
        #expect(RelayAddress.normalize("WS://host:1/")?.absoluteString == "ws://host:1/v1alpha1")
        #expect(RelayAddress.normalize("wss://host/custom")?.absoluteString == "wss://host/custom")
        #expect(RelayAddress.normalize("") == nil)
        #expect(RelayAddress.normalize("ftp://host") == nil)
    }
}
