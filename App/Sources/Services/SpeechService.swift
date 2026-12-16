import Foundation
import AVFoundation
import Speech
import NaturalLanguage

/// Dictation (speech to text) and spoken replies (text to speech) using Apple's frameworks (spec §24).
/// No always-on listening: the microphone runs only while the user holds a session open.
@MainActor
@Observable
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate {
    enum State: Equatable {
        case idle
        case listening
        case speaking
        case unavailable(String)
    }

    private(set) var state: State = .idle
    private(set) var transcript = ""
    /// 0…1, drives the sphere while listening or speaking.
    private(set) var level: Double = 0

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let synthesizer = AVSpeechSynthesizer()
    private var levelTimer: Timer?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func requestPermissions() async -> Bool {
        let speech = await Self.requestSpeechAuthorization()
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        return speech && microphone
    }

    /// Starts listening in the given language ("en", "it", "es").
    func startListening(language: String) async {
        stopSpeaking()
        guard await requestPermissions() else {
            state = .unavailable("Microphone or speech recognition permission was denied. Enable it in System Settings > Privacy & Security.")
            return
        }
        let locale = Locale(identifier: Self.localeIdentifier(for: language))
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            state = .unavailable("Speech recognition isn't available for this language right now.")
            return
        }
        transcript = ""
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.makeTapBlock(request: request) { [weak self] level in self?.level = level })
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            state = .unavailable("The microphone couldn't start: \(error.localizedDescription)")
            return
        }
        state = .listening
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in
                guard let self else { return }
                if let text { self.transcript = text }
                if finished { self.finishListening() }
            }
        }
    }

    /// System callbacks arrive on background queues, so they must not be main-actor closures.
    nonisolated private static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated private static func makeTapBlock(request: SFSpeechAudioBufferRecognitionRequest,
                                                 onLevel: @escaping @MainActor @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let request = request
        return { buffer, _ in
            request.append(buffer)
            let level = rms(buffer)
            Task { @MainActor in onLevel(level) }
        }
    }

    /// Stops listening and returns what was heard.
    @discardableResult
    func stopListening() -> String {
        request?.endAudio()
        finishListening()
        return transcript
    }

    private func finishListening() {
        guard state == .listening else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        level = 0
        state = .idle
    }

    func speak(_ text: String, rate: Double, voiceIdentifier: String?) {
        stopSpeaking()
        let utterance = AVSpeechUtterance(string: text)
        let language = Self.detectLanguage(text)
        if let voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier), voice.language.hasPrefix(language) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: Self.localeIdentifier(for: language))
        }
        utterance.rate = Float(AVSpeechUtteranceMinimumSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate) * Float(rate))
        state = .speaking
        startLevelAnimation()
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        stopLevelAnimation()
        if state == .speaking { state = .idle }
    }

    private func startLevelAnimation() {
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.level = Double.random(in: 0.25...0.8) }
        }
    }

    private func stopLevelAnimation() {
        levelTimer?.invalidate()
        levelTimer = nil
        level = 0
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.stopLevelAnimation()
            if self.state == .speaking { self.state = .idle }
        }
    }

    static func detectLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .italian, .spanish]
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue ?? "en"
    }

    static func localeIdentifier(for language: String) -> String {
        switch language.prefix(2) {
        case "it": return "it-IT"
        case "es": return "es-ES"
        default: return "en-US"
        }
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<count { sum += channel[index] * channel[index] }
        let rms = sqrt(sum / Float(count))
        return Double(min(1, rms * 12))
    }
}
