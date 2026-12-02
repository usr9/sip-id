import AppKit

@MainActor
final class SoundFX {
    static let shared = SoundFX()
    private init() {}

    func playLockEngage() {
        play(systemSound: "Tink", volume: 0.45)
    }

    func playVesselAcquired() {
        play(systemSound: "Pop", volume: 0.35)
    }

    func playShutterTick() {
        play(systemSound: "Morse", volume: 0.28)
    }

    func playVerified() {
        play(systemSound: "Glass", volume: 0.65)
    }

    func playRejected() {
        play(systemSound: "Basso", volume: 0.55)
    }

    private func play(systemSound name: String, volume: Float) {
        guard SettingsStore.shared.soundEffectsEnabled else { return }
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = volume
        sound.stop()
        sound.play()
    }
}
