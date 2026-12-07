import Foundation
import Testing
@testable import PiKit

@Suite struct SlashCommandsTests {
    let remote = [
        SlashCommand(name: "review", description: "Code prüfen", origin: .extension),
        SlashCommand(name: "skill:pdf-tools", description: "PDFs", origin: .skill),
        SlashCommand(name: "fix-tests", description: "Tests reparieren", origin: .prompt),
    ]

    func all(_ r: String) -> Bool { true }

    func parse(_ input: String, remote: [SlashCommand]? = nil, takes: [String]? = nil) -> SlashParse {
        SlashCommands.parse(input, remote: remote ?? self.remote) { takes?.contains($0) ?? true }
    }

    @Test func plainTextAndPathsAreNoCommands() {
        #expect(parse("Hallo") == .text)
        #expect(parse("/Users/simon/src ist kaputt") == .text)
        #expect(parse("/") == .text)
        #expect(parse("  kein /compact") == .text)
    }

    @Test func mapsBuiltinsToActions() {
        #expect(parse("/compact") == .action(.compact(instructions: "")))
        #expect(parse("/compact  nur das Wichtigste ") == .action(.compact(instructions: "nur das Wichtigste")))
        #expect(parse("/new") == .action(.newSession))
        #expect(parse("/model") == .action(.showModels))
        #expect(parse("/model ollama/qwen") == .action(.setModel(query: "ollama/qwen")))
        #expect(parse("/thinking high") == .action(.thinking(.high)))
        #expect(parse("/thinking Sehr hoch") == .action(.thinking(.xhigh)))
        #expect(parse("/name Mein Projekt") == .action(.rename("Mein Projekt")))
        #expect(parse("/name") == .action(.showRename))
        #expect(parse("/reload") == .action(.reload))
        #expect(parse("/clone") == .action(.clone))
        #expect(parse("/resume") == .action(.showResume))
        #expect(parse("/tree") == .action(.showTree))
        #expect(parse("/fork") == .action(.forkHint))
        #expect(parse("/stats") == .action(.showStats))
        #expect(parse("/quit") == .action(.quit))
    }

    @Test func ignoresCaseOfNames() {
        #expect(parse("/Compact") == .action(.compact(instructions: "")))
        #expect(parse("/THINKING LOW") == .action(.thinking(.low)))
        #expect(parse("/Review src") == .action(.prompt("/review src")))
    }

    @Test func refusesBadArguments() {
        guard case .refused = parse("/thinking") else { Issue.record("ohne Stufe"); return }
        guard case .refused(let why) = parse("/thinking turbo") else { Issue.record("falsche Stufe"); return }
        #expect(why.contains("turbo"))
        guard case .refused = parse("/new jetzt") else { Issue.record("Argument zu /new"); return }
    }

    @Test func sendsSessionCommandsAsPromptText() {
        #expect(parse("/review") == .action(.prompt("/review")))
        #expect(parse("/review  src/app.ts") == .action(.prompt("/review src/app.ts")))
        #expect(parse("/skill:pdf-tools merge a.pdf") == .action(.prompt("/skill:pdf-tools merge a.pdf")))
    }

    @Test func refusesUnknownCommandsOnceTheListIsKnown() {
        guard case .refused(let why) = parse("/frobnicate") else { Issue.record("unbekannt"); return }
        #expect(why.contains("/frobnicate"))
        // Ohne Liste (alte Extension) entscheidet pi.
        #expect(SlashCommands.parse("/frobnicate x", remote: nil, takes: all) == .action(.prompt("/frobnicate x")))
    }

    @Test func refusesBuiltinsTheSessionDoesNotTake() {
        guard case .refused = parse("/compact", takes: ["prompt"]) else { Issue.record("compact"); return }
        // /model ohne Argument braucht nur die Liste, mit Argument auch set_model.
        #expect(parse("/model", takes: ["list_models"]) == .action(.showModels))
        guard case .refused = parse("/model qwen", takes: ["list_models"]) else { Issue.record("set_model"); return }
    }

    @Test func availableFiltersByRequests() {
        let names = SlashCommands.available(remote: remote) { ["compact", "rename"].contains($0) }.map(\.name)
        #expect(names == ["compact", "name", "review", "skill:pdf-tools", "fix-tests"])
        // Ein Befehl einer Extension mit dem Namen eines eingebauten bleibt draußen.
        let shadow = SlashCommands.available(remote: [SlashCommand(name: "compact", description: "", origin: .extension)], takes: all)
        #expect(shadow.filter { $0.name == "compact" }.map(\.origin) == [.pi])
    }

    @Test func suggestsByPrefixWordAndLetters() {
        let commands = SlashCommands.available(remote: remote, takes: all)
        #expect(SlashCommands.suggestions(for: "/", in: commands).count == commands.count)
        #expect(SlashCommands.suggestions(for: "/c", in: commands).map(\.name) == ["compact", "clone"])
        #expect(SlashCommands.suggestions(for: "/pdf", in: commands).map(\.name) == ["skill:pdf-tools"])
        #expect(SlashCommands.suggestions(for: "/ftst", in: commands).map(\.name) == ["fix-tests"])
        // Anfang zuerst, dann was die Buchstaben der Reihe nach enthält.
        #expect(SlashCommands.suggestions(for: "/RE", in: commands).map(\.name) == ["reload", "resume", "review", "tree"])
        // Mit Leerzeichen werden Argumente getippt: keine Liste mehr.
        #expect(SlashCommands.suggestions(for: "/compact ", in: commands).isEmpty)
        #expect(SlashCommands.suggestions(for: "Hallo", in: commands).isEmpty)
        // Ein ganz getippter Befehl ohne Argumente braucht keine Liste.
        #expect(SlashCommands.suggestions(for: "/reload", in: commands).isEmpty)
        #expect(SlashCommands.suggestions(for: "/compact", in: commands).map(\.name) == ["compact"])
    }

    @Test func matchesModels() {
        func choice(_ provider: String, _ id: String, _ name: String = "") -> ModelChoice {
            ModelChoice(model: ModelRef(provider: provider, id: id, name: name), reasoning: false, contextWindow: 0, images: false)
        }
        let models = [choice("ollama", "qwen4:35b-a3b", "Qwen 4"), choice("ollama", "llama4"), choice("anthropic", "claude-x", "Claude X")]
        #expect(SlashCommands.matchModel("ollama/llama4", in: models) == .unique(models[1]))
        #expect(SlashCommands.matchModel("LLAMA4", in: models) == .unique(models[1]))
        #expect(SlashCommands.matchModel("qwen 4", in: models) == .unique(models[0]))
        #expect(SlashCommands.matchModel("claude", in: models) == .unique(models[2]))
        #expect(SlashCommands.matchModel("ollama", in: models) == .ambiguous([models[0], models[1]]))
        #expect(SlashCommands.matchModel("gpt", in: models) == .none)
    }

    @Test func readsThinkingLevels() {
        #expect(SlashCommands.thinkingLevel("off") == .off)
        #expect(SlashCommands.thinkingLevel("Aus") == .off)
        #expect(SlashCommands.thinkingLevel("max") == .max)
        #expect(SlashCommands.thinkingLevel("") == nil)
    }
}
