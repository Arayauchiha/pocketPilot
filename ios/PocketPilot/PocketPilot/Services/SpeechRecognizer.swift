import AVFoundation
import Foundation
import Observation

private actor AudioCaptureActor {
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?

    func start(url: URL) throws {
        stopInternal()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let newRecorder = try AVAudioRecorder(url: url, settings: settings)
        newRecorder.prepareToRecord()
        newRecorder.record()

        recorder = newRecorder
        recordingURL = url
    }

    func stop() -> URL? {
        let url = recordingURL
        stopInternal()
        return url
    }

    func cancel() {
        let url = recordingURL
        stopInternal()
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func stopInternal() {
        recorder?.stop()
        recorder = nil
        recordingURL = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
@Observable
final class SpeechRecognizer {
    var transcript: String = ""
    var isRecording: Bool = false
    var isTranscribing: Bool = false
    var errorMessage: String?

    private let capture = AudioCaptureActor()

    func toggleRecording(baseURL: String, onTextReady: @escaping (String) -> Void) {
        if isRecording {
            Task { await stopAndTranscribe(baseURL: baseURL, onTextReady: onTextReady) }
        } else {
            Task { await startRecording() }
        }
    }

    func startRecording() async {
        errorMessage = nil

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            errorMessage = "Enable Microphone access in Settings to speak to Pilot."
            return
        }

        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pilot_voice_\(UUID().uuidString).m4a")
            try await capture.start(url: url)
            isRecording = true
        } catch {
            errorMessage = "Could not start microphone: \(error.localizedDescription)"
            await capture.cancel()
            isRecording = false
        }
    }

    func stopAndTranscribe(baseURL: String, onTextReady: @escaping (String) -> Void) async {
        isRecording = false
        guard let url = await capture.stop() else { return }
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else { return }

            isTranscribing = true
            defer { isTranscribing = false }

            let client = PocketPilotAPIClient(baseURLString: baseURL)
            let res = try await client.transcribeAudio(base64: data.base64EncodedString(), mimeType: "audio/mp4")
            transcript = res.transcript
            onTextReady(res.transcript)
        } catch {
            errorMessage = "Voice transcription failed: \(error.localizedDescription)"
        }
    }

    func stopRecording() {
        isRecording = false
        Task { await capture.cancel() }
    }
}
