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
    let failures = sample("""
    {"outcome":"failed","role":"PRIVATE"}
    {"outcome":"empty","error":"PRIVATE"}
    {"outcome":"access","provider":"PRIVATE"}
    """)
    check("report: failed reviews, empty replies and access changes count",
          failures.contains("Recent replies   3") && failures.contains("Failed   1") &&
          failures.contains("Empty reply   1") && failures.contains("Access changed   1") && !failures.contains("PRIVATE"), "")

    let id = UUID().uuidString, questions = (0..<4).map { _ in UUID().uuidString }
    check("feedback: an absent or incomplete survey stays offline",
          FeedbackSurvey(id: nil, questions: questions) == nil &&
          FeedbackSurvey(id: id, questions: Array(questions.dropLast())) == nil &&
          FeedbackSurvey(id: id, questions: Array(repeating: questions[0], count: 4)) == nil &&
          FeedbackSurvey(id: id, questions: ["malformed"] + questions.dropFirst()) == nil, "")
    guard let survey = FeedbackSurvey(id: id, questions: questions) else {
        return check("feedback: complete survey", false, "")
    }
    let submission = UUID()
    func payload(_ draft: FeedbackDraft) -> [String: Any]? {
        survey.properties(for: draft, submission: submission)
    }
    check("feedback: partial or invalid answers cannot be submitted",
          payload(FeedbackDraft(message: "  \n", email: "foo@example.invalid", report: output)) == nil &&
          payload(FeedbackDraft(message: "Test", email: "missing-at.invalid")) == nil &&
          payload(FeedbackDraft(message: String(repeating: "a", count: 4001))) == nil, "")
    let draft = FeedbackDraft(category: .idea, message: "  Add shortcuts  ")
    let fields = questions.map { "$survey_response_" + $0 }
    let event = payload(draft) ?? [:]
    check("feedback: completed survey includes only its required answers by default",
          event.count == 6 && event["$survey_id"] as? String == id && event["$survey_completed"] as? Bool == true &&
          event["$survey_submission_id"] as? String == submission.uuidString &&
          (event["$survey_questions"] as? [[String: String]])?.compactMap { $0["id"] } == questions &&
          event[fields[0]] as? String == "Idea" && event[fields[1]] as? String == "Add shortcuts" &&
          event[fields[2]] == nil && event[fields[3]] == nil && draft.copy == "Idea\n\nAdd shortcuts", "")
    var attached = FeedbackDraft(category: .bug, message: "Missing reply", email: "me@example.invalid", report: output)
    let withReport = payload(attached) ?? [:]
    check("feedback: optional contact and approved summary use separate answers",
          withReport[fields[2]] as? String == "me@example.invalid" && withReport[fields[3]] as? String == output &&
          attached.copy.hasSuffix(output) && JSONSerialization.isValidJSONObject(withReport), "")
    attached.report = nil
    attached.email = ""
    check("feedback: removing contact and attachment removes both from the payload and copy",
          payload(attached)?[fields[2]] == nil && payload(attached)?[fields[3]] == nil &&
          attached.copy == "Bug\n\nMissing reply", "")

    let form = FeedbackForm()
    form.draft = draft
    check("feedback: editing and a missing destination do not send",
          form.state == .editing && form.begin(nil) == nil && form.state == .editing, "")
    guard let request = form.begin(survey) else { return check("feedback: valid submission", false, "") }
    check("feedback: one send at a time", form.state == .sending && form.begin(survey) == nil, "")
    form.finish(accepted: false)
    check("feedback: failure keeps the draft editable", form.draft == draft && form.state == .editing && !form.notice.isEmpty, "")
    let retry = form.begin(survey)
    check("feedback: manual retries reuse a single survey submission",
          retry?.id == request.id && retry?.sender == request.sender && retry?.batch == request.batch &&
          retry?.created == request.created && retry?.attempt == 2 && request.attempt == 1, "")
    form.finish(accepted: false)
    form.draft.message += " please"
    let changed = form.begin(survey)
    check("feedback: an edited submission has a fresh event and sender",
          changed != nil && changed?.id != request.id && changed?.sender != request.sender, "")
    form.finish(accepted: true)
    check("feedback: an accepted response cannot be submitted twice", form.state == .submitted && form.begin(survey) == nil, "")
}
