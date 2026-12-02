import AVFoundation
import Observation
import Speech

@MainActor @Observable
final class VoiceInput {
    enum Phase { case idle, preparing, listening, finishing }
    private(set) var phase = Phase.idle
    private(set) var level = 0.0
    private(set) var message: String?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var session = UUID()
    private var finishTimeout: Task<Void, Never>?

    func start(update: @escaping @MainActor (String) -> Void) {
        guard phase == .idle else { return }
        let id = UUID()
        session = id
        phase = .preparing
        message = nil
        Task { await prepare(id: id, update: update) }
    }

    private func prepare(id: UUID, update: @escaping @MainActor (String) -> Void) async {
        guard session == id else { return }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        guard session == id else { return }
        guard mic else { fail("Allow microphone access in System Settings → Privacy & Security."); return }
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
        }
        guard session == id else { return }
        guard speech == .authorized else { fail("Allow Speech Recognition in System Settings → Privacy & Security."); return }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            fail("On-device dictation is unavailable for the current language. Check Keyboard → Dictation in System Settings.")
            return
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { fail("Connect a microphone and try again."); return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        do {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] audio, _ in
                Task { @MainActor in
                    guard let self, self.session == id, self.phase == .listening else { return }
                    let buffer = AVAudioPCMBuffer(copying: audio)
                    self.request?.append(buffer)
                    self.level = Self.level(for: buffer)
                }
            }
        } catch { fail(error.localizedDescription); return }
        self.request = request
        self.engine = engine
        recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let problem = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.session == id else { return }
                if let text, !text.isEmpty { update(text) }
                if final { self.cancel() }
                else if let problem { self.fail(problem) }
            }
        }
        do { try engine.start(); phase = .listening }
        catch { fail(error.localizedDescription) }
    }

    static func level(for buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        return min(1, Double(sqrt(sum / Float(buffer.frameLength))) * 4)
    }

    func finish() {
        guard phase == .listening else { cancel(); return }
        phase = .finishing
        stopAudio()
        finishTimeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            cancel()
        }
    }

    private func stopAudio() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        request?.endAudio()
        request = nil
        level = 0
    }

    func cancel() {
        session = UUID()
        finishTimeout?.cancel()
        finishTimeout = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        phase = .idle
        message = nil
    }

    private func fail(_ explanation: String) {
        cancel()
        message = explanation
    }
}
