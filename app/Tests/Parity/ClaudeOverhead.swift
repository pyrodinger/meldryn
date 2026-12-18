import Foundation

@MainActor func claudeOverheadParity() {
    let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
    let env = ClaudeEngine.launchEnvironment(["PWD": "/wrong", "PATH": "/custom", "LANG": "en_US.UTF-8"],
                                              executable: URL(fileURLWithPath: "/tools/claude"), folder: folder)
    check("Claude · launch uses the chat folder", env["PWD"] == folder.resolvingSymlinksInPath().path &&
          env["PATH"]?.hasPrefix("/tools:") == true && env["PATH"]?.hasSuffix(":/custom") == true &&
          env["LANG"] == "en_US.UTF-8", "")

    let control: [String: Any] = ["type": "control_response", "response": ["tools": [
        ["name": "read", "inputSchema": ["properties": ["to": ["type": "integer"], "from": ["type": "integer"]]]]
    ]]]
    let wire = (try? ClaudeEngine.wireLine(control)) ?? Data()
    let expected = #"{"response":{"tools":[{"inputSchema":{"properties":{"from":{"type":"integer"},"to":{"type":"integer"}}},"name":"read"}]},"type":"control_response"}"#
    check("Claude · nested MCP schemas keep stable order", String(decoding: wire, as: UTF8.self) == expected + "\n", "")

    let old = "<full_outputs>Graph this tomorrow</full_outputs>\n\n<missed>Screenshot</missed>\n\n"
    let quote = "Replying to Claude message:\n> Preview\n> the chart tomorrow\n\n"
    check("Claude · past outputs and quotes add no reminders", ClaudeEngine.reminder(for: old + quote + "Read app.swift") == nil &&
          ClaudeEngine.reminder(for: "Read app.swift") == nil, "")
    let current = ClaudeEngine.reminder(for: old + quote + "Show me a graph and screenshot tomorrow.") ?? ""
    check("Claude · related reminders share one block", current.components(separatedBy: "<system-reminder>").count == 2 &&
          current.hasSuffix("</system-reminder>") && current.contains("User time") && current.contains("defaultScale 2") &&
          current.contains("```chart") && current.contains("No chart tools"), "\(current.utf8.count) bytes")
    let root = URL(fileURLWithPath: "/tmp/Project A")
    func hint(_ text: String) -> String? { ClaudeEngine.reminder(for: text, workspace: root) }
    let investigate = "Investigate the checkout bug in pricing.py and invoice.py."
    check("Claude · first source inspection suggests reusable reads only when allowed",
          ClaudeEngine.reminder(for: investigate, workspace: root, sourceTask: true)?.contains("parallel Read") == true &&
          ClaudeEngine.reminder(for: investigate + " No tools.", workspace: root, sourceTask: true) == nil &&
          ClaudeEngine.reminder(for: investigate, sourceTask: true) == nil && hint(investigate) == nil, "")
    check("Claude · direct path for an explicitly named source file",
          hint("Read only gate.py. Explain the result.")?.contains("/tmp/Project A/gate.py") == true &&
          hint("Please inspect `src/view.swift`")?.contains("/tmp/Project A/src/view.swift") == true, "")
    check("Claude · no inferred paths for excluded or ambiguous inputs",
          ["Read ../other/hidden.swift", "Read /private/tmp/app.py", "Read file.py without tools",
           "Read https://example.org", "Read the report", "Read folder/../../other.py",
           "Explain the login bug", "Read a.py;echo"].allSatisfy { hint($0) == nil } &&
          ClaudeEngine.reminder(for: "Read app.py", workspace: URL(fileURLWithPath: "/tmp/<tag>")) == nil, "")
}
