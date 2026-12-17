import Foundation

func catalogParity() {
    func models(_ ids: String...) -> [ModelChoice] {
        ids.map { ModelChoice(id: $0, name: $0, hint: "") }
    }
    let sol = "gpt-6.2-sol", astra = "gpt-6.3-astra"
    let gpt = models(sol, astra)
    check("catalog: Astra ranks above Sol", ModelPreferences.resolve(in: gpt, provider: .openai) == astra, "")
    check("catalog: Fable ranks above Opus", ModelPreferences.resolve(in: models("opus", "fable"), provider: .claude) == "fable", "")
    check("catalog: prefer newest regular Grok", ModelPreferences.resolve(in: models("grok-4.7-build-fast", "grok-4.6", "grok-4.7"), provider: .grok) == "grok-4.7", "")
    check("catalog: named model wins", ModelPreferences.resolve(in: gpt, provider: .openai, named: astra, pinned: sol) == astra, "")
    check("catalog: pin overrides latest", ModelPreferences.resolve(in: gpt, provider: .openai, pinned: sol) == sol, "")
    check("catalog: removed models require a choice",
          ModelPreferences.resolve(in: gpt, provider: .openai, pinned: "unavailable") == nil &&
          ModelPreferences.resolve(in: gpt, provider: .openai, named: "gone", pinned: astra) == nil, "")
    check("catalog: no automatic pick from stale or empty list",
          ModelPreferences.resolve(in: gpt, provider: .openai, fresh: false) == nil &&
          ModelPreferences.resolve(in: gpt, provider: .openai, pinned: astra, fresh: false) == nil &&
          ModelPreferences.resolve(in: gpt, provider: .openai, named: sol, fresh: false) == sol &&
          ModelPreferences.resolve(in: [], provider: .openai) == nil, "")
    let unknown = models("gpt-6.x", "gpt-experimental")
    check("catalog: unknown order requires deliberate choice", ModelPreferences.resolve(in: unknown, provider: .openai) == nil &&
          ModelPreferences.resolve(in: unknown, provider: .openai, named: "gpt-experimental") == "gpt-experimental", "")
    let raw = [[], [sol], ["opus", "Opus", ""], [sol, "", ""], [sol, "Duplicate", ""]]
    check("catalog: malformed, wrong-provider and duplicate rows are ignored",
          ModelChoice.validatedCatalog(raw, provider: .openai) == [[sol, sol, "", ""]], "")
    check("catalog: unsupported thinking levels use a reported alternative",
          ModelPreferences.supportedEffort("max", levels: ["low", "high"]) == "low" &&
          ModelPreferences.supportedEffort("max", levels: ["low", "medium"]) == "medium", "")
}
