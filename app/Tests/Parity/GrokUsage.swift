import Foundation

@MainActor func grokUsageParity(_ work: URL) {
    // Emulate the stdio handshake and billing replies without opening a model session.
    let tool = work.appendingPathComponent("grok-usage")
    let log = work.appendingPathComponent("grok-usage.log")
    let program = #"""
    #!/usr/bin/python3 -I
    import json, os, pathlib, select, sys
    source = os.fdopen(0, "rb", buffering=0)
    log = pathlib.Path(__file__).with_suffix(".log")
    assert sys.argv[1:] == ["agent", "stdio"]
    assert json.loads(source.readline())["method"] == "initialize"
    early = bool(select.select([source], [], [], 0.08)[0])
    print('{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}', flush=True)
    request = json.loads(source.readline())
    assert request["method"] == "_x.ai/billing"
    attempt = len(log.read_text().splitlines()) + 1
    with log.open("a") as f:
        print("early" if early else "ready", file=f)
    if attempt <= FAILURES:
        print('{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"Billing authentication expired"}}', flush=True)
    else:
        print('{"jsonrpc":"2.0","id":2,"result":{"config":{"creditUsagePercent":37.0,"currentPeriod":{"end":"2099-01-01T00:00:00Z"}}}}', flush=True)
    """#
    func run(failures: Int, switched: Bool = false) -> ([LimitRead], [String]) {
        try! "".write(to: log, atomically: true, encoding: .utf8)
        try! program.replacingOccurrences(of: "FAILURES", with: String(failures)).write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        var results: [LimitRead] = []
        var cancelled = false
        Limits.grok(tool, patience: 3, isCurrent: {
            cancelled = switched
            return !switched
        }) { results.append($0) }
        let deadline = Date().addingTimeInterval(8)
        while results.isEmpty && !cancelled && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return (results, try! String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init))
    }
    let (normal, first) = run(failures: 0)
    check("Grok waits for initialization", first == ["ready"] && normal.count == 1 && normal.first?.usage?.weekly == 0.37,
          "One billing read after startup")
    let (recovered, attempts) = run(failures: 1)
    check("Grok recovers without hiding the account", attempts == ["ready", "ready"] && recovered.count == 1 &&
          UsagePanel.tightest(recovered.first?.usage)?.0 == 63, "Only the final reading reaches the menu")
    let (denied, retries) = run(failures: 3)
    check("Grok stops retrying invalid credentials", retries.count == 2 && denied == [.signedOut],
          "A lasting rejection still clears the account")
    let (stale, reads) = run(failures: 1, switched: true)
    check("Grok drops a retry after switching accounts", stale.isEmpty && reads == ["ready"],
          "A pending check cannot query the next account or sign it out")
}
