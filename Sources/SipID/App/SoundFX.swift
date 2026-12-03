import AppKit
import AVFoundation

/// Tiny synthesized sound palette (soft sine chimes, Face ID–style), rendered once at launch.
/// Output-only audio engine: no microphone access is ever requested.
@MainActor
final class SoundFX {
    enum Cue: CaseIterable {
        case lockEngage
        case vesselAcquired
        case sipStart
        case shutter
        case captureComplete
        case verified
        case rejected
        case tooShort
    }

    static let shared = SoundFX()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat?
    private var buffers: [Cue: AVAudioPCMBuffer] = [:]
    private var engineReady = false

    private init() {
        format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)
        guard let format else { return }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.55
        for cue in Cue.allCases {
            buffers[cue] = Self.render(cue, format: format)
        }
    }

    func play(_ cue: Cue) {
        guard SettingsStore.shared.soundEffectsEnabled else { return }
        guard let buffer = buffers[cue], startEngineIfNeeded() else {
            fallback(cue)
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func startEngineIfNeeded() -> Bool {
        if engineReady, engine.isRunning { return true }
        do {
            engine.prepare()
            try engine.start()
            engineReady = true
            return true
        } catch {
            engineReady = false
            return false
        }
    }

    private func fallback(_ cue: Cue) {
        let name: String
        switch cue {
        case .lockEngage: name = "Tink"
        case .vesselAcquired, .sipStart: name = "Pop"
        case .shutter, .captureComplete: name = "Tink"
        case .verified: name = "Glass"
        case .rejected, .tooShort: name = "Basso"
        }
        NSSound(named: NSSound.Name(name))?.play()
    }

    // MARK: - Synthesis

    private struct Note {
        let freq: Double
        let start: Double
        let duration: Double
        let gain: Double
        var harmonics: [(Double, Double)] = [(2, 0.18), (3, 0.06)]
    }

    private static func notes(for cue: Cue) -> [Note] {
        switch cue {
        case .lockEngage:
            return [Note(freq: 1318.5, start: 0, duration: 0.30, gain: 0.30), Note(freq: 987.8, start: 0.085, duration: 0.42, gain: 0.30)]
        case .vesselAcquired:
            return [Note(freq: 1760, start: 0, duration: 0.14, gain: 0.22), Note(freq: 2349.3, start: 0.05, duration: 0.16, gain: 0.16)]
        case .sipStart:
            return [Note(freq: 880, start: 0, duration: 0.22, gain: 0.22), Note(freq: 1174.7, start: 0.07, duration: 0.26, gain: 0.20)]
        case .shutter:
            return [Note(freq: 2637, start: 0, duration: 0.05, gain: 0.16, harmonics: []), Note(freq: 3520, start: 0.012, duration: 0.04, gain: 0.08, harmonics: [])]
        case .captureComplete:
            return [Note(freq: 1568, start: 0, duration: 0.18, gain: 0.20), Note(freq: 2093, start: 0.06, duration: 0.22, gain: 0.18)]
        case .verified:
            return [
                Note(freq: 1046.5, start: 0.00, duration: 0.50, gain: 0.26),
                Note(freq: 1318.5, start: 0.07, duration: 0.50, gain: 0.24),
                Note(freq: 1568.0, start: 0.14, duration: 0.55, gain: 0.22),
                Note(freq: 2093.0, start: 0.21, duration: 0.75, gain: 0.20)
            ]
        case .rejected:
            return [
                Note(freq: 392, start: 0, duration: 0.22, gain: 0.30, harmonics: [(3, 0.22), (5, 0.08)]),
                Note(freq: 311.1, start: 0.13, duration: 0.32, gain: 0.30, harmonics: [(3, 0.22), (5, 0.08)])
            ]
        case .tooShort:
            return [Note(freq: 659.3, start: 0, duration: 0.16, gain: 0.20), Note(freq: 587.3, start: 0.08, duration: 0.22, gain: 0.20)]
        }
    }

    private static func render(_ cue: Cue, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let notes = notes(for: cue)
        let sampleRate = format.sampleRate
        let total = (notes.map { $0.start + $0.duration }.max() ?? 0.2) + 0.02
        let frameCount = AVAudioFrameCount(total * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frameCount
        for i in 0..<Int(frameCount) { channel[i] = 0 }

        for note in notes {
            let startFrame = Int(note.start * sampleRate)
            let length = Int(note.duration * sampleRate)
            let attack = 0.004 * sampleRate
            let decay = note.duration / 4.5
            for n in 0..<length {
                let idx = startFrame + n
                guard idx < Int(frameCount) else { break }
                let t = Double(n) / sampleRate
                let env = min(1.0, Double(n) / attack) * exp(-t / decay)
                var sample = sin(2 * .pi * note.freq * t)
                for (mult, g) in note.harmonics {
                    sample += g * sin(2 * .pi * note.freq * mult * t)
                }
                channel[idx] += Float(sample * env * note.gain)
            }
        }

        var peak: Float = 0
        for i in 0..<Int(frameCount) { peak = max(peak, abs(channel[i])) }
        if peak > 0.95 {
            let scale = 0.95 / peak
            for i in 0..<Int(frameCount) { channel[i] *= scale }
        }
        return buffer
    }
}
