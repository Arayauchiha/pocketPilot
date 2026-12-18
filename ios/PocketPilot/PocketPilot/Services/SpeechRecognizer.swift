import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class SpeechRecognizer {
    var transcript: String = ""
    var isRecording: Bool = false
    var isTranscribing: Bool = false
    var errorMessage: String?

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?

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
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)

            let url = FileManager.default.temporaryDirectory.appendingPathComponent("pilot_voice_\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]

            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            newRecorder.prepareToRecord()
            newRecorder.record()

            self.recorder = newRecorder
            self.recordingURL = url
            self.isRecording = true
        } catch {
            errorMessage = "Could not start microphone: \(error.localizedDescription)"
            stopRecording()
        }
    }

    func stopAndTranscribe(baseURL: String, onTextReady: @escaping (String) -> Void) async {
        recorder?.stop()
        recorder = nil
        isRecording = false

        guard let url = recordingURL else { return }
        defer {
            try? FileManager.default.removeItem(at: url)
            recordingURL = nil
        }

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
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
            recordingURL = nil
        }
    }
}
