import Foundation

func reportParity() {
    func sample(_ rows: String, _ version: String = "0.3.0") -> String {
        ProblemReport.render(Data(rows.utf8), version: version,
                             system: OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 1))
    }
    let output = sample("""
    {"outcome":"done","prep":0.25,"text":2,"total":3,"provider":"PRIVATE","model":"/PRIVATE","role":"PRIVATE"}
    {"outcome":"network","first":0.5,"text":1,"total":4,"error":"PRIVATE","path":"PRIVATE"}
    {"outcome":"PRIVATE","tools":27}
    {"outcome":"stopped","total":-1}
    broken
    """)
    check("report: aggregates only known outcomes", output.contains("Recent replies   3") && output.contains("Network   1") &&
          output.contains("Stopped   1") && !output.contains("PRIVATE"), "")
    check("report: actual numeric observations only", output.contains("First word   1.500 s (2)") &&
          output.contains("Total   3.500 s (2)") && !output.contains("Tool time"), "")
    check("report: version fields and missing diagnostics", output.contains("Meldryn 0.3.0\nmacOS 14.2.1") &&
          sample("", "PRIVATE").hasPrefix("Meldryn source\n") && sample("").contains("No recent"), "")
    let rows = "{\"outcome\":\"network\"}\n" + String(repeating: "{\"outcome\":\"done\"}\n", count: 100)
    check("report: recent sample bounded", sample(rows).contains("Completed   100") && !sample(rows).contains("Network"), "")
}
