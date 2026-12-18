import Foundation

@MainActor func briefingParity() {
    let memory = SharedMemory.shared
    let profile = UserDefaults.standard
    let instructions = profile.string(forKey: "instructions")
    let call = profile.string(forKey: "profileCallMe")
    let id = UUID().uuidString, other = UUID().uuidString
    let app = "Fixture standing instructions"
    let old = "Before launch \(id)"
    let revised = "Correction \(id)"
    guard let fact = memory.add(old, by: "Fixture") else {
        return check("Briefing fixture setup", false, "Failed to create synthetic fact")
    }
    defer {
        memory.remove(fact.id)
        profile.set(instructions, forKey: "instructions")
        profile.set(call, forKey: "profileCallMe")
        Told.store(id, nil)
        Told.store(other, nil)
    }
    profile.removeObject(forKey: "instructions")
    profile.removeObject(forKey: "profileCallMe")
    let opening = Briefing(app: app)
    let launch = opening.launchNote()
    memory.update(fact.id, revised)
    profile.set("Keep all examples in Swift.", forKey: "instructions")
    opening.opening(new: true)
    opening.named(id, was: nil)
    let delta = opening.news(for: id) ?? ""
    check("Briefing · edits during provider startup reach the first request",
          launch.contains(old) && !launch.contains(revised) && !launch.contains("examples in Swift") &&
          delta.contains(revised) && delta.contains("examples in Swift") && !delta.contains(old) && !delta.contains(app), "")

    opening.invalidate()
    profile.removeObject(forKey: "instructions")
    let retry = Briefing(app: app)
    retry.opening(new: false)
    let replay = retry.news(for: id) ?? ""
    check("Briefing · failed updates replay corrections and withdrawals across restart",
          replay.contains(revised) && replay.contains("removed their own instructions") &&
          !replay.contains("examples in Swift") && !replay.contains(app), "")
    _ = retry.submitted(extra: replay.utf8.count)
    let restarted = Briefing(app: app)
    restarted.opening(new: false)
    let recovered = restarted.news(for: id) ?? ""
    check("Briefing · crash before completion retries pending sections",
          recovered == replay && !recovered.isEmpty, "")
    _ = restarted.submitted(extra: recovered.utf8.count)
    restarted.confirm()
    restarted.invalidate()
    check("Briefing · stopping before the next send leaves confirmed updates alone",
          Told.isCurrent(id, app: app) && restarted.news(for: id) == nil, "")

    let delayed = Briefing(app: app)
    _ = delayed.launchNote()
    delayed.opening(new: true)
    memory.remove(fact.id)
    let withdrawn = delayed.news(for: nil) ?? ""
    delayed.named(other, was: nil)
    delayed.invalidate()
    let again = delayed.news(for: other) ?? ""
    check("Briefing · a failed turn whose thread ID arrived late retries its withdrawal once",
          withdrawn.contains("Shared memory") && again.contains("Shared memory") &&
          !again.contains(revised) && !again.contains(app) && delayed.news(for: other) == nil, "")

    let newer = restarted.news(for: id) ?? ""
    restarted.confirm()
    Told.store(other, nil)
    restarted.named(other, was: id)
    check("Briefing · replacement threads cannot inherit another thread's delivery marks",
          newer.contains("Shared memory") && restarted.news(for: other)?.contains(app) == true, "")

    for note in [Told.app, CodexEngine.desktopNote, GrokEngine.desktopNote] {
        profile.removeObject(forKey: "profileCallMe")
        profile.set("Call me Lee.", forKey: "instructions")
        Told.store(id, Told.now(app: note))
        profile.removeObject(forKey: "instructions")
        profile.set("Lee", forKey: "profileCallMe")
        let provider = Briefing(app: note)
        let fresh = provider.launchNote()
        let changed = provider.news(for: id) ?? ""
        provider.confirm()
        let preference = UserProfile.instructions()
        check("Briefing · new and resumed chats avoid routine name use",
              [fresh, changed].allSatisfy { $0.contains(preference) && !$0.contains("Call me Lee.") } &&
              changed.contains("replace any earlier") && provider.news(for: id) == nil, "")
    }
}
