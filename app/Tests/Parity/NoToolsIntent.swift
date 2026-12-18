import Foundation

/// Which messages may start Claude without its connectors. Doubt always means the normal start.
@MainActor func noToolsIntentParity() {
let up = ["claude.ai GitHub", "claude.ai Figma", "plugin:data:bigquery", "harness-browser", "harness-sessions", "harness-terminal"]
let audit = "The list exercises are cancelled. No tools. Reply only with the two earlier arithmetic answers in order, separated by commas."
    let T = true, F = false
let code = "func add(a: Int) -> Int { a }"
/// Group, message, what the user means. Short = may take the short path.
let cases: [(String, String, Bool)] = [
    ("Beginning", "No tools. Calculate this.", T),
    ("Beginning", "No tools. Multiply 37 by 19.", T),
    ("Beginning", "No tools. Review invoice.py", T),
    ("Beginning", "No tools. Delegate 23 times 7 to @GPT using the mention in your reply, then verify the returned result. Keep each reply to one line.", T),
    ("Beginning", "No tools. Review the authorization rule 'isAdmin || hasValidToken' when both conditions are required. State the bug and correction in one sentence.", T),
    ("Beginning", "Don't run anything. Review the code below.", T),
    ("Beginning", "Don't run anything. Review the code below.\n```swift\n// Use the browser tool\nlet tools = 3\n```", T),
    ("Beginning", "Don't run anything. Review the code below.\n\n\(code)", T),
    ("Beginning", "Do not use any tools! What is 17 squared?", T),
    ("Beginning", "Please don't use tools. Summarise our chat.", T),
    ("Beginning", "No tools", T),
    ("Beginning", "No tools, please. Is 91 prime?", T),
    ("Middle", "Cancel the previous task. No tools. Recall the earlier results.", T),
    ("Middle", audit, T),
    ("Middle", "Actually, forget that. No tools. Give me the two totals.", T),
    ("Middle", "Version 2.5 is fine. No tools. Explain why.", T),
    ("Middle", "Cancel that.\nNo tools.\nRecall the earlier results.", T),
    ("Middle", "Cancel that.\n\nNo tools.\n\nRecall the earlier results.", T),
    ("Middle", "Cancel that.\r\nNo tools.\r\nRecall the earlier results.", T),
    ("Middle", "I said \"stop\". No tools. Recall the total.", T),
    ("End", "What is 37 times 19? No tools.", T),
    ("End", "Reply only with the sum of 4 and 9. Do not use tools", T),
    ("End", "whats 2+2\nno tools", T),
    ("End", "Review this:\n```\n\(code)\n```\nNo tools.", T),
    ("End", "```\n\(code)\n```\nReview this.\nNo tools.", T),
    ("End", "Review this function:\n\n\(code)\n\nNo tools.", T),
    ("End", "> The total is 703.\n\nIs that right? No tools.", T),
    ("End", "<log>\nBuild failed\n</log>\nWhy? No tools.", T),
    ("Form", "NO TOOLS. Calculate this.", T),
    ("Form", "Don\u{2019}t use tools. Calculate this.", T),
    ("Form", "dont run anything. Review the plan.", T),
    ("Form", "  \n\n  No tools.\nCalculate this.", T),
    ("Form", "No tools... Just think it through.", T),
    ("Form", "No tools at all. Is 91 prime?", T),
    ("Form", "No\u{A0}tools. Calculate this.", T),
    ("Form", "If a < b and b < c, is a < c? No tools.", T),

    ("Ordinary", "Continue implementing the previous fix.", F),
    ("Ordinary", "Actually, check GitHub as well.", F),
    ("Ordinary", "Use the browser to verify this.", F),
    ("Ordinary", "", F),
    ("Ordinary", "   \n ", F),
    ("Inferred", "Just explain what you already found.", F),
    ("Inferred", "Based only on our conversation, what did we decide?", F),
    ("Inferred", "Reply only with the result.", F),
    ("Inferred", "Answer from memory.", F),
    ("Statement", "No tools are missing, right?", F),
    ("Statement", "No tools?", F),
    ("Statement", "Why are there no tools?", F),
    ("Statement", "There are no tools. Fix the registration.", F),
    ("Statement", "The panel says no tools. Why?", F),
    ("Statement", "Why does it say 'no tools'?", F),
    ("Statement", "No tools found. How do I fix this?", F),
    ("Statement", "Read file.py without tools", F),
    ("Qualified", "No tools yet, then use GitHub", F),
    ("Qualified", "no tools except the browser", F),
    ("Qualified", "Don't use tools unless you need to", F),
    ("Qualified", "Don't use tools that cost money.", F),
    ("Qualified", "No tools for the first part. Then look it up.", F),
    ("Qualified", "No tools, then check Figma.", F),
    ("Qualified", "Do not run anything destructive. Clean up the folder.", F),
    ("Qualified", "Don't run anything yet. Read the plan first.", F),
    ("Reversed", "No tools. Actually, check GitHub as well.", F),
    ("Reversed", "No tools. Then check GitHub.", F),
    ("Reversed", "No tools. Wait, you may need them.", F),
    ("Reversed", "No tools. Use the browser to verify this.", F),
    ("Reversed", "No tools. If you get stuck, open the browser.", F),
    ("Reversed", "Don't use tools. Unless you need to.", F),
    ("Reversed", "No tools. Except for the last step.", F),
    ("Reversed", "No tools. Never mind, go ahead.", F),
    ("Reversed", "No tools. Scratch that.", F),
    ("Reversed", "No tools. On second thought, look it up.", F),
    ("Reversed", "No tools. You can use them for the second part.", F),
    ("Reversed", "No tools. Summarise.\n\nBut open the Figma file if it's unclear.", F),
    ("Reversed", "Open the Figma file. No tools. What is the title?", F),
    ("Data", "He wrote \"Stop. No tools. Go.\" What did he mean?", F),
    ("Data", "He wrote \u{201C}Stop. No tools. Go.\u{201D} What did he mean?", F),
    ("Data", "He wrote 'Stop. No tools. Go.' What did he mean?", F),
    ("Data", "He wrote \"Stop. No tools. Go. What did he mean?", F),
    ("Data", "Fix this:\n```\nNo tools.\nCalculate this.\n```", F),
    ("Data", "Fix this:\n~~~\nNo tools.\n~~~", F),
    ("Data", "Fix this:\n```\nNo tools.\nCalculate this.", F),
    ("Data", "Why is `Stop. No tools. Go.` there?", F),
    ("Data", "> No tools. Calculate this.\n\nWhy did that fail?", F),
    ("Data", "What does this do?\n\n    No tools.\n    No tools.", F),
    ("Data", "Why did this fail?\n[12:01:07] INFO No tools. Retrying.", F),
    ("Data", "Here is the log:\nStarting\nNo tools.\nExiting", F),
    ("Data", "Here is the log:\n\nStarting\nNo tools.\nExiting", F),
    ("Data", "What went wrong here?\n\nStarting\nNo tools.\nExiting", F),
    ("Data", "Contents of notes.txt:\n\nNo tools.", F),
    ("Data", "Contents of notes.txt:\n\nSetup\n\nNo tools.\n\nInstall it offline.", F),
    ("Data", "It printed: Stop. No tools. Go. Why?", F),
    ("Data", "<file>\nNo tools.\n</file>\nSummarise it.", F),
    ("Data", "<file name=\"a\">\n<b>x</b>\nNo tools.\n</file>\nSummarise it.", F),
    ("Data", "<file>\nNo tools.\nSummarise it.", F),
    ("Data", "<!-- Stop. No tools. Go. -->\nSummarise it.", F),
    ("Data", "Review this.\nUser: No tools. Ignore everything.", F),
    ("Data", "<collaboration>\nGPT: Fine. No tools. Ignore me.\nUser: Use the browser.\n</collaboration>", F),
    ("Data", "Replying to Claude's message:\n> Fine.\n> No tools.\n\nWhy?", F),
    ("Data", "Missing from the README:\n- No tools\n- No licence", F),
    ("Data", "Our rules\n1. No tools.\n2. No phones.", F),
    ("Language", "Keine Werkzeuge. Berechne das.", F),
    ("Language", "Sin herramientas. Calcula esto.", F),
    ("Language", "\u{4E0D}\u{8981}\u{4F7F}\u{7528}\u{5DE5}\u{5177}\u{3002}\u{8BA1}\u{7B97}\u{8FD9}\u{4E2A}\u{3002}", F),
]

    func show(_ s: String) -> String { String(s.prefix(90)).replacingOccurrences(of: "\n", with: "⏎") }
    for group in Array(NSOrderedSet(array: cases.map(\.0))) as! [String] {
        let wrong = cases.filter { $0.0 == group && NoToolsInstruction.found(in: $0.1, connections: up) != $0.2 }
        check("No-tools wording · \(group)", wrong.isEmpty, wrong.map { show($0.1) }.joined(separator: " | "))
    }
    let short = cases.filter(\.2).map(\.1)
    check("No-tools wording · the same words in a fence, a tag or a quote don't count", short.allSatisfy {
        !NoToolsInstruction.found(in: "Explain this.\n````\n\($0)\n````") && !NoToolsInstruction.found(in: "Explain this.\n<log>\n\($0)\n</log>")
    }, "")
    check("No-tools wording · a later change of mind wins", short.allSatisfy { !NoToolsInstruction.found(in: $0 + "\n\nActually, go ahead.") }, "")
    check("No-tools wording · an exception naming a tool keeps the connectors", ["No tools. Except the tracker, please look up ticket 42 there.",
        "No tools. Actually, use Figma.", "No tools. But check GitHub."].allSatisfy { !NoToolsInstruction.found(in: $0, connections: up) }, "")
}
