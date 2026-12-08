import Testing
@testable import PiKit

@Suite struct QuickActionsTests {
    private func session(_ id: String, subtitle: String = "mac · src") -> SharedSession {
        SharedSession(id: id, title: "Titel \(id)", subtitle: subtitle)
    }

    @Test func hoechstensDreiSessionsUndDerNeueAgent() {
        let actions = QuickAction.list(sessions: ["a", "b", "c", "d"].map { session($0) }, canLaunch: true)
        #expect(actions.map(\.target) == [.session("a"), .session("b"), .session("c"), .newAgent])
        #expect(actions[0].title == "Titel a")
        #expect(actions[0].subtitle == "mac · src")
    }

    @Test func neuerAgentNurWennEinRechnerStartenKann() {
        let actions = QuickAction.list(sessions: [session("a")], canLaunch: false)
        #expect(actions.map(\.target) == [.session("a")])
        #expect(QuickAction.list(sessions: [], canLaunch: false).isEmpty)
    }

    @Test func leererUntertitelEntfaellt() {
        let actions = QuickAction.list(sessions: [session("a", subtitle: "")], canLaunch: false)
        #expect(actions[0].subtitle == nil)
    }

    @Test func hinUndZurueck() {
        for action in QuickAction.list(sessions: [session("a")], canLaunch: true) {
            #expect(QuickAction.target(type: action.type, userInfo: action.userInfo) == action.target)
        }
    }

    @Test func fremdeOderKaputteKurzbefehleWerdenIgnoriert() {
        #expect(QuickAction.target(type: "com.example.other", userInfo: nil) == nil)
        #expect(QuickAction.target(type: QuickAction.sessionType, userInfo: nil) == nil)
        #expect(QuickAction.target(type: QuickAction.sessionType, userInfo: [QuickAction.sessionKey: ""]) == nil)
        #expect(QuickAction.target(type: QuickAction.sessionType, userInfo: [QuickAction.sessionKey: 7]) == nil)
    }
}
