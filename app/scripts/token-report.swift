// Run with swift app/scripts/token-report.swift [cutover-UTC] < replies.jsonl
// Supply the time a new build actually started, e.g. 2026-12-17T12:00:00Z,
// for separate before and after samples. No session, provider or network access.
import Foundation

struct Counts: Decodable {
    let at: Date
    let steps, read, cached, written: Int?
    var knownRead: Int? { read.flatMap { $0 > 0 ? $0 : nil } }
    var knownCache: Int? {
        guard let r = knownRead, let cached, (0...r).contains(cached) else { return nil }
        return cached
    }
    var uncached: Int? {
        guard let r = knownRead, let hit = knownCache else { return nil }
        return r - hit
    }
}

func describe(_ label: String, _ rows: [Counts]) {
    guard !rows.isEmpty else { return }
    print("\(label) · \(rows.count) \(rows.count == 1 ? "reply" : "replies")")
    for (name, values) in [("read", rows.compactMap(\.knownRead)),
                           ("cached", rows.compactMap(\.knownCache)),
                           ("uncached", rows.compactMap(\.uncached)),
                           ("written", rows.compactMap(\.written).filter { $0 >= 0 })] {
        if values.isEmpty { print("  \(name) unavailable"); continue }
        let total = values.reduce(0.0) { $0 + Double($1) }
        print("  \(name) \(String(format: "%.0f", total)) total · \(String(format: "%.1f", total / Double(values.count))) per reported reply · \(values.count) reported")
    }
}

func report(_ label: String, _ rows: [Counts]) {
    describe(label, rows)
    describe("No tools", rows.filter { $0.steps == 0 })
    describe("1–4 steps", rows.filter { (1...4).contains($0.steps ?? -1) })
    describe("5+ steps", rows.filter { ($0.steps ?? -1) >= 5 })
}

let decoder = JSONDecoder()
decoder.dateDecodingStrategy = .iso8601
let args = CommandLine.arguments.dropFirst()
let cutover = args.first.flatMap { ISO8601DateFormatter().date(from: $0) }
if args.count > 1 || (!args.isEmpty && cutover == nil) {
    fputs("Expected one optional ISO 8601 timestamp.\n", stderr)
    exit(2)
}
var before = [Counts](), after = [Counts](), skipped = 0
while let line = readLine() {
    guard let row = try? decoder.decode(Counts.self, from: Data(line.utf8)) else { skipped += 1; continue }
    if let cutover, row.at < cutover { before.append(row) } else { after.append(row) }
}
print("Reported tokens only. Read includes cached and uncached tokens. Workloads and cache state may differ.")
if skipped > 0 { print("Skipped \(skipped) malformed records.") }
if cutover != nil { report("Before", before) }
report(cutover == nil ? "All" : "After", after)
