import AVFoundation
import Foundation
import NexusCore
import Observation

/// What records an audio note into a file: the system's recorder, or a stand-in in tests.
@MainActor
protocol NoteRecorder: AnyObject {
    var currentTime: TimeInterval { get }
    /// Whether it records now.
    func record() -> Bool
    func stop()
}

@MainActor
final class SystemNoteRecorder: NoteRecorder {
    private let recorder: AVAudioRecorder

    init?(_ url: URL) {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else { return nil }
        recorder = r
    }

    var currentTime: TimeInterval { recorder.currentTime }
    func record() -> Bool { recorder.record() }
    func stop() { recorder.stop() }
}

/// An audio note while it's recorded. Its file isn't encrypted, whatever the document is, so it's gone
/// however the recording ends.
@MainActor
@Observable
final class AudioNoteRecording {
    private(set) var elapsed: Double = 0
    @ObservationIgnored private let recorder: any NoteRecorder
    @ObservationIgnored private let files: PrivateFiles
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var timer: Timer?

    /// Records from now on; nil if it can't.
    init?(files: PrivateFiles, recorder make: @MainActor (URL) -> (any NoteRecorder)?) {
        guard let url = try? files.url(named: "Note.m4a") else { return nil }
        guard let recorder = make(url), recorder.record() else {
            files.remove(url)
            return nil
        }
        self.files = files
        self.url = url
        self.recorder = recorder
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.elapsed = self?.recorder.currentTime ?? 0 }
        }
    }

    /// Stops, and hands over what was recorded.
    func finish() -> (Data, Double)? {
        let length = recorder.currentTime
        recorder.stop()
        let data = try? Data(contentsOf: url)
        end()
        return data.map { ($0, length) }
    }

    /// Stops, and drops it.
    func cancel() {
        recorder.stop()
        end()
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        files.remove(url)
    }
}

extension CanvasController {
    func startAudioNote() {
        guard audioNote == nil else { return }
        recordingStopped = false
        audioNote = AudioNoteRecording(files: privateFiles, recorder: noteRecorder)
    }

    /// Stop and Save.
    func finishAudioNote(on node: NodeID) {
        guard let note = audioNote else { return }
        audioNote = nil
        if let (data, length) = note.finish() { setAudio(data, duration: length, on: node) }
    }

    /// The popover closed, or the document was locked.
    func cancelAudioNote() {
        audioNote?.cancel()
        audioNote = nil
    }
}
