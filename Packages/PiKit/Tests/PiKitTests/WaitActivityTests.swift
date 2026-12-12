import Testing
@testable import PiKit

@Suite struct WaitActivityTests {
    private func detect(_ command: String) -> WaitActivity? {
        WaitActivity.detect(command: command)
    }

    /// Simons Fall vom 08.12.: Schleife, die alle 30 s die Checks abfragt.
    @Test func schleifeUmGhPrChecks() {
        let command = """
        cd ~/src/proxy && for i in $(seq 1 40); do out=$(gh pr checks 890 2>&1); \
        echo "$out" | grep -q pending || break; sleep 30; done; echo "$out"
        """
        let activity = detect(command)
        #expect(activity == WaitActivity(kind: .ci, pr: 890, seconds: 30))
        #expect(activity?.label == "Wartet auf CI · PR 890 · alle 30 s")
    }

    @Test func ghPrChecksWatchMitIntervall() {
        #expect(detect("gh pr checks 12 --watch --interval 20") == WaitActivity(kind: .ci, pr: 12, seconds: 20))
        #expect(detect("gh pr checks --watch -i 15 #34") == WaitActivity(kind: .ci, pr: 34, seconds: 15))
        #expect(detect("gh pr checks --interval=5 --watch") == WaitActivity(kind: .ci, seconds: 5))
    }

    @Test func prAlsURLOderOhneNummer() {
        #expect(detect("gh pr checks https://github.com/a/b/pull/77 --watch")?.pr == 77)
        let current = detect("gh pr checks --watch")
        #expect(current == WaitActivity(kind: .ci))
        #expect(current?.label == "Wartet auf CI")
    }

    @Test func werteVonSchalternSindKeinePR() {
        #expect(detect("gh pr checks --repo me/app --json name,state 5")?.pr == 5)
        #expect(detect("gh pr checks --interval 30")?.pr == nil)
    }

    @Test func ghRunWatch() {
        let activity = detect("gh run watch 123456 --exit-status -i 10")
        #expect(activity == WaitActivity(kind: .ci, run: "123456", seconds: 10))
        #expect(activity?.label == "Wartet auf CI · Lauf 123456 · alle 10 s")
    }

    @Test func ghPrViewMitStatusCheckRollup() {
        let command = "until gh pr view 890 --json statusCheckRollup -q '.statusCheckRollup[].conclusion' | grep -qv ''; do sleep 45; done"
        #expect(detect(command) == WaitActivity(kind: .ci, pr: 890, seconds: 45))
        #expect(detect("gh pr view 890 --json title") == nil)
    }

    @Test func ghApiAufCheckRuns() {
        let command = "while true; do gh api repos/a/b/commits/abc/check-runs | jq .; sleep 1m; done"
        #expect(detect(command) == WaitActivity(kind: .ci, seconds: 60))
        #expect(detect("gh api repos/a/b/pulls/9/comments") == nil)
    }

    @Test func andereSchleifeMitSleep() {
        let activity = detect("while ! curl -sf localhost:8080/health; do sleep 2; done")
        #expect(activity == WaitActivity(kind: .poll, seconds: 2))
        #expect(activity?.label == "Wartet · alle 2 s")
    }

    @Test func einzelnesSleep() {
        #expect(detect("sleep 90")?.label == "Wartet 90 s")
        #expect(detect("sleep 0") == nil)
        // sleep vor einem anderen Befehl ist kein reines Warten.
        #expect(detect("sleep 5 && make test") == nil)
    }

    @Test func gewoehnlicheBefehleSindKeinWarten() {
        #expect(detect("make test") == nil)
        #expect(detect("for f in *.swift; do wc -l $f; done") == nil)
        #expect(detect("gh pr create --fill") == nil)
        #expect(detect("") == nil)
    }

    @Test func nurBashToolMitCommand() {
        let args = #"{"command":"gh pr checks 3 --watch"}"#
        #expect(WaitActivity.detect(tool: "bash", arguments: args)?.pr == 3)
        #expect(WaitActivity.detect(tool: "read", arguments: args) == nil)
        #expect(WaitActivity.detect(tool: "bash", arguments: "kein json") == nil)
    }

    @Test func letzteZeileDerAusgabe() {
        #expect(ToolOutputLine.last(in: nil) == nil)
        #expect(ToolOutputLine.last(in: "") == nil)
        #expect(ToolOutputLine.last(in: "a\nb\n\n  \n") == "b")
        #expect(ToolOutputLine.last(in: "Laden 10%\rLaden 50%\rLaden 90%") == "Laden 90%")
        #expect(ToolOutputLine.last(in: "\u{1B}[1;32m✓ build\u{1B}[0m  2m3s\n") == "✓ build  2m3s")
        // Rückwärts-Scan: leere Zeilen und der letzte Trenner werden
        // übersprungen, genau wie der frühere Split mit omitEmpty.
        #expect(ToolOutputLine.last(in: "a\r\nb\r\n") == "b")
        #expect(ToolOutputLine.last(in: "\r\n\n\r") == nil)
        #expect(ToolOutputLine.last(in: "\u{1B}[0m") == nil)
        #expect(ToolOutputLine.last(in: "einzeln") == "einzeln")
    }
}
