import AVFoundation
import Speech

/// Speech to text on this Mac. Words go into the message box; nothing is sent until you press send.
/// Uses on-device recognition when the Mac supports it, so audio never leaves the machine.
@Observable
final class Dictation {
    static let shared = Dictation()
    private(set) var listening = false
    private(set) var started = Date()
    private(set) var level: Float = 0
    var error: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer()
    private var base = ""
    private var onText: ((String) -> Void)?

    /// `base` is what's already typed; spoken words are added after it.
    func start(base: String, onText: @escaping (String) -> Void) {
        error = nil
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.error = "Turn on Speech Recognition for Meldryn in System Settings › Privacy & Security."
                    return
                }
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async {
                        guard ok else { self.error = "Turn on the microphone for Meldryn in System Settings › Privacy & Security."; return }
                        self.begin(base: base, onText: onText)
                    }
                }
            }
        }
    }

    private func begin(base: String, onText: @escaping (String) -> Void) {
        guard let recognizer, recognizer.isAvailable else { error = "Dictation isn't available right now."; return }
        self.base = base.isEmpty || base.hasSuffix(" ") ? base : base + " "
        self.onText = onText
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            req.append(buffer)
            guard let ch = buffer.floatChannelData?[0] else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(1, buffer.frameLength)))
            DispatchQueue.main.async { self?.level = min(1, rms * 12) }
        }
        do { engine.prepare(); try engine.start() } catch { self.error = "Couldn't use the microphone."; return }
        task = recognizer.recognitionTask(with: req) { [weak self] result, err in
            guard let self else { return }
            if let result {
                let text = self.base + result.bestTranscription.formattedString
                DispatchQueue.main.async { self.onText?(text) }
            }
            if err != nil || (result?.isFinal ?? false) { DispatchQueue.main.async { self.finish() } }
        }
        started = Date()
        listening = true
    }

    func stop() { request?.endAudio(); finish() }

    private func finish() {
        guard listening else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        task?.finish()
        task = nil
        request = nil
        listening = false
        level = 0
    }
}
