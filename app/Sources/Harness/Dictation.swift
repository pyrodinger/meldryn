import AVFoundation
import Speech

/// Speech to text on this Mac. Words go into the message box; nothing is sent until you press send.
/// On macOS 26 and later it uses Apple's long-form engine, which keeps going through pauses and adds
/// punctuation. Older Macs use the earlier recognizer. Audio stays on the Mac when its language is installed.
@Observable
final class Dictation {
    static let shared = Dictation()
    private(set) var listening = false
    private(set) var started = Date()
    private(set) var level: Float = 0
    var error: String?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var sound: AsyncStream<AVAudioPCMBuffer>.Continuation?
    @ObservationIgnored private var micChange: NSObjectProtocol?
    @ObservationIgnored private var heard = Heard()
    @ObservationIgnored private var read: () -> String = { "" }
    @ObservationIgnored private var write: (String) -> Void = { _ in }
    @ObservationIgnored private var authorization = 0
    @ObservationIgnored private var turn = 0            // late words from an earlier go are dropped
    @ObservationIgnored private var whenDone: (() -> Void)?

    /// Spoken words go after what's in the box. You can type or fix words while talking.
    func start(read: @escaping () -> String, write: @escaping (String) -> Void) {
        authorization += 1
        let request = authorization
        error = nil
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard request == self.authorization else { return }
                guard status == .authorized else {
                    self.error = "Turn on Speech Recognition for Meldryn in System Settings › Privacy & Security."
                    return
                }
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async {
                        guard request == self.authorization else { return }
                        guard ok else { self.error = "Turn on the microphone for Meldryn in System Settings › Privacy & Security."; return }
                        self.begin(read, write)
                    }
                }
            }
        }
    }

    private func begin(_ read: @escaping () -> String, _ write: @escaping (String) -> Void) {
        guard !listening else { return }
        drop()
        self.read = read; self.write = write
        heard = Heard(base: read())
        // The microphone opens first and the sound waits in line, so the first words aren't lost while the engine loads.
        let (stream, line) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        sound = line
        do { try openMic() } catch { closeMic(); self.error = "Couldn't use the microphone."; return }
        micChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.listening else { return }   // headphones came or went: carry on with the new microphone
            do { try self.openMic() } catch { self.error = "The microphone was disconnected."; self.stop() }
        }
        started = Date(); listening = true
        let mine = turn
        Task { [weak self] in
            var problem: String?
            let hear: (String, Bool) -> Void = { words, final in DispatchQueue.main.async { self?.add(words, final: final, turn: mine) } }
            do {
                if #available(macOS 26, *), let locale = await LongSpeech.locale() { try await LongSpeech.run(stream, locale: locale, hear: hear) }
                else { problem = await Self.older(stream, hear: hear) }
            } catch { problem = "Dictation stopped. Click the microphone to carry on." }
            DispatchQueue.main.async { self?.ended(mine, problem) }
        }
    }

    private func add(_ words: String, final: Bool, turn: Int) {
        guard turn == self.turn else { return }
        heard.follow(read())
        heard.add(words, final: final)
        write(heard.text)
    }

    /// Stop listening. The last words are settled first, then `then` runs.
    func stop(then: (() -> Void)? = nil) {
        authorization += 1
        guard listening else { then?(); return }
        whenDone = then
        closeMic()
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.ended(mine, nil) }
    }

    /// Forget any words still on their way, because the message has gone.
    func drop() { authorization += 1; turn += 1; whenDone = nil; if listening { closeMic() } }

    private func ended(_ turn: Int, _ problem: String?) {
        guard turn == self.turn else { return }
        self.turn += 1
        if listening { closeMic() }
        if let problem { error = problem }
        let then = whenDone; whenDone = nil; then?()
    }

    private func openMic() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let line = sound
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            line?.yield(buffer)
            guard let ch = buffer.floatChannelData?[0] else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(1, buffer.frameLength)))
            DispatchQueue.main.async { self?.level = min(1, rms * 12) }
        }
        engine.prepare()
        try engine.start()
    }

    private func closeMic() {
        listening = false
        if let m = micChange { NotificationCenter.default.removeObserver(m) }
        micChange = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        sound?.finish(); sound = nil
        level = 0
    }

    /// The recognizer before macOS 26. It starts a new transcript after a pause, so each one is kept as it ends.
    private static func older(_ stream: AsyncStream<AVAudioPCMBuffer>, hear: @escaping (String, Bool) -> Void) async -> String? {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return "Dictation isn't available right now." }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.contextualStrings = Heard.names
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let feed = Task { for await b in stream { req.append(b) }; req.endAudio() }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            var last = "", over = false
            _ = recognizer.recognitionTask(with: req) { result, err in
                if let result {
                    let now = result.bestTranscription.formattedString
                    if Heard.restarted(last, now) { hear(last, true) }
                    if !now.isEmpty { last = now; hear(now, false) }
                }
                if !over, err != nil || result?.isFinal == true { over = true; hear(last, true); k.resume() }
            }
        }
        feed.cancel()
        return nil
    }
}

/// What's been said so far: settled words stay, and only the part still being worked out can change.
struct Heard {
    static let names = ["Meldryn", "Claude", "Opus", "Sonnet", "Haiku", "Fable", "Astra", "GPT", "Codex", "Grok", "Figma"]
    private var base = ""
    private var tail = ""       // may still change
    private var written: String?
    private var skip = false    // you rewrote the words being worked out; leave them as you put them

    init(base: String = "") { self.base = base }

    var text: String { Self.join(base, Self.tidy(tail)) }

    mutating func add(_ words: String, final: Bool) {
        if !skip { tail = words }
        if final { base = text; tail = ""; skip = false }
        written = text
    }

    /// You typed in the box while talking: keep your version and go on from there.
    mutating func follow(_ box: String) {
        guard let written, box != written else { return }
        let end = Self.tidy(tail)
        if !end.isEmpty, box.hasSuffix(end) { base = String(box.dropLast(end.count)) }
        else { base = box; skip = !tail.isEmpty; tail = "" }
        self.written = box
    }

    static func join(_ a: String, _ b: String) -> String {
        a.isEmpty || b.isEmpty || a.last!.isWhitespace ? a + b : a + " " + b
    }

    /// Drops "um" and "uh", and spells the app's own name right.
    static func tidy(_ s: String) -> String {
        func sub(_ t: String, _ p: String, _ w: String) -> String { t.replacingOccurrences(of: p, with: w, options: [.regularExpression, .caseInsensitive]) }
        let um = #"\b(?:u+m+|u+h+m*|e+r+m+)\b"#
        let plain = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = sub(plain, #",\s*"# + um + #"\s*,"#, ",")
        t = sub(t, #",?\s*"# + um + #"(?=\s*[.?!])"#, "")
        t = sub(t, um + #"[,.]?\s*"#, "")
        t = sub(t, #"\bm[ea]ldr[aeiouy]n\b"#, "Meldryn")
        t = sub(t, #"\s{2,}"#, " ").trimmingCharacters(in: .whitespaces)
        guard t.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return plain.first?.isUppercase == true ? t.prefix(1).uppercased() + t.dropFirst() : t
    }

    /// Whether the older recognizer began again instead of adding to what it had.
    static func restarted(_ old: String, _ new: String) -> Bool {
        let a = old.lowercased().split(separator: " "), b = new.lowercased().split(separator: " ")
        return a.count >= 2 && !b.isEmpty && b.count <= a.count / 2 && a.first != b.first
    }
}

/// Apple's on-device engine for long speech, macOS 26 and later.
@available(macOS 26, *)
enum LongSpeech {
    /// Your language, if the Mac has it ready. If not, macOS fetches it for next time and the older recognizer fills in.
    static func locale() async -> Locale? {
        guard SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return nil }
        _ = try? await AssetInventory.reserve(locale: l)
        let t = transcriber(l)
        if await AssetInventory.status(forModules: [t]) == .installed { return l }
        Task { try? await AssetInventory.assetInstallationRequest(supporting: [t])?.downloadAndInstall() }
        return nil
    }

    private static func transcriber(_ l: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    /// Listens until the sound ends, however long the gaps. `hear` gets words, and whether they're settled.
    static func run(_ sound: AsyncStream<AVAudioPCMBuffer>, locale: Locale, hear: @escaping (String, Bool) -> Void) async throws {
        let t = transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .lingering))
        let context = AnalysisContext()
        context.contextualStrings[.general] = Heard.names
        try await analyzer.setContext(context)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw CocoaError(.featureUnsupported) }
        let words = Task { for try await r in t.results { hear(String(r.text.characters), r.isFinal) } }
        let (input, line) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do {
            try await analyzer.start(inputSequence: input)
            var converter: AVAudioConverter?
            for await b in sound {
                if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: format); converter?.primeMethod = .none }
                if let c = converter, let out = convert(b, c, format) { line.yield(AnalyzerInput(buffer: out)) }
            }
            line.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await words.value
        } catch { line.finish(); words.cancel(); await analyzer.cancelAndFinishNow(); throw error }
    }

    private static func convert(_ b: AVAudioPCMBuffer, _ c: AVAudioConverter, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let room = AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / b.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
        var given = false
        c.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : b
        }
        return out.frameLength > 0 ? out : nil
    }
}
