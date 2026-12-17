import Foundation

@MainActor func efficiencyParity() {
    check("Local titles keep the first request and stay bounded",
          AppModel.title(from: "\n  Can you please fix checkout?\nMore details") == "Fix checkout?" &&
          AppModel.title(from: String(repeating: "hello ", count: 30)).count <= 48 &&
          AppModel.title(from: " ") == "New chat", "")
    let use = TokenUse(claude: ["input_tokens": 40, "cache_creation_input_tokens": 5, "cache_read_input_tokens": 7, "output_tokens": 4])
    check("Claude usage includes cache reads and writes once", use.read == 52 && use.cached == 7 && use.made == 5 && use.written == 4, "")
    let answer = Data(#"[{"type":"system"},{"type":"result","result":" Done " }]"#.utf8)
    check("Linked Claude answers still parse without the background helper",
          (try? ClaudeSessions.answer(answer, errors: Data(), ok: true).get()) == "Done" &&
          (try? ClaudeSessions.answer(answer, errors: Data(), ok: false).get()) == nil, "")

    let refs = (1...150).map { "ref_\($0): button \"View product \($0)\"" }.joined(separator: "\n")
    let text = String(repeating: "Item in stock. ", count: 45)
    let turn = Meter(ready: false)
    func page(_ body: String, _ controls: String, url: String = "/catalog") -> Browser.PageSnapshot {
        .init(title: "Catalog", address: url, excerpt: body, controls: controls)
    }
    let list = page(text, refs)
    let full = list.render(for: turn, afterAction: false)
    let repeated = list.render(for: turn, afterAction: true)
    let changed = page(text + " Sold", refs).render(for: turn, afterAction: true)
    let updated = page(text + " Sold", refs + "\nref_151").render(for: turn, afterAction: true)
    check("Browser suppresses only identical action sections",
          full.contains(refs) && full.contains(text) && !repeated.contains(refs) && repeated.contains("read_page") &&
          changed.contains(" Sold") && !changed.contains(refs) && updated.contains("ref_151") && updated.contains(refs), "")
    check("Browser explicit reads, different pages, new turns and side runs get full results",
          list.render(for: turn, afterAction: false) == full && list.render(for: turn, afterAction: false) == full &&
          page(text, refs, url: "/cart").render(for: turn, afterAction: true).contains(refs) &&
          list.render(for: Meter(ready: true), afterAction: true) == full && list.render(for: nil, afterAction: true) == full, "")
    let line = "Waiting for the dev server to accept connections.\n"
    let raw = "Building\n" + String(repeating: line, count: 100) + "Error\n" + line
    let short = Terminals.automaticOutput(raw)
    check("Terminal preview preserves the count, errors and nonconsecutive output",
          short == "Building\n" + line + "[Meldryn: previous line repeated 99 more times]\nError\n" + line &&
          Terminals.automaticOutput("a\na\nb") == "a\na\nb", "")
    print("Fixture bytes, page + 5 identical actions \(6 * full.utf8.count) -> \(full.utf8.count + 5 * repeated.utf8.count), terminal \(raw.utf8.count) -> \(short.utf8.count)")
}
