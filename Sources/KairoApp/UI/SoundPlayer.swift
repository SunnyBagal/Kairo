// Owner: Bunny / UI lane (t2w). Alert sound: a macOS system sound, chosen by config "alertSound".
import AppKit
import AVFoundation

/// Plays a sound file on its own serial queue. Opening the audio device on the first play takes
/// 150-250 ms; on the main thread that froze the pet during the first alert of a burst (measured).
private final class AudioBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "kairo.sound", qos: .userInitiated)
    private var player: AVAudioPlayer?  // queue-confined

    init(url: URL) {
        queue.async { [self] in
            player = try? AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
        }
    }

    func play() { queue.async { [self] in player?.currentTime = 0; player?.play() } }
    func stop() { queue.async { [self] in player?.stop() } }
}

/// Where NSSound(named:) looks for system sounds, so the same file can be played off the main thread.
enum SystemSounds {
    static let dirs: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds"),
        URL(fileURLWithPath: "/Library/Sounds"),
        URL(fileURLWithPath: "/System/Library/Sounds"),
    ]
    static let exts = ["aiff", "aif", "wav", "caf", "m4a", "mp3"]

    static func url(named name: String) -> URL? {
        for dir in dirs {
            for ext in exts {
                let u = dir.appendingPathComponent(name).appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
        }
        return nil
    }
}

/// Plays one system sound per alert batch. A "batch" is one event (a usage.alert carries every
/// crossing of a refresh), and a cooldown folds bursts of high-priority producer events into one sound.
///
/// `alertSound` (config.json, Phase 2): any system sound name NSSound(named:) can find, such as
/// Glass, Ping, Pop or Tink (/System/Library/Sounds, /Library/Sounds, ~/Library/Sounds), or "none".
/// Missing or empty means "Glass". An unknown name falls back to Glass and logs a warning.
@MainActor
final class SoundPlayer {
    static let mutedDefaultsKey = "Kairo.muted"
    static let defaultSoundName = "Glass"

    private let defaults: UserDefaults
    private let cooldown: TimeInterval
    private var lastPlay: Date = .distantPast
    /// Validated with NSSound(named:); played through `audio` (background queue) when the file is found.
    private var sound: NSSound?
    private var audio: AudioBox?
    /// The name actually in use ("none" when silent by config).
    private(set) var soundName: String = SoundPlayer.defaultSoundName
    /// Number of sounds started (counted even when the config says "none"). For tests and logs.
    private(set) var playCount = 0
    var onChange: (() -> Void)?

    var isMuted: Bool {
        get { defaults.bool(forKey: Self.mutedDefaultsKey) }
        set {
            defaults.set(newValue, forKey: Self.mutedDefaultsKey)
            if newValue { sound?.stop(); audio?.stop() }
            onChange?()
        }
    }

    /// false when config says "none".
    var hasSound: Bool { sound != nil }
    /// true when playback runs off the main thread.
    var playsOffMain: Bool { audio != nil }

    init(alertSound: String? = nil, defaults: UserDefaults = .standard, cooldown: TimeInterval = 3) {
        self.defaults = defaults
        self.cooldown = cooldown
        setAlertSound(alertSound)
    }

    /// Applies the config value. Safe to call again when config changes.
    func setAlertSound(_ configured: String?) {
        let name = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        sound?.stop(); audio?.stop()
        audio = nil
        if name.lowercased() == "none" {
            sound = nil
            soundName = "none"
        } else if let s = NSSound(named: NSSound.Name(name.isEmpty ? Self.defaultSoundName : name)) {
            sound = s
            soundName = name.isEmpty ? Self.defaultSoundName : name
        } else {
            NSLog("Kairo UI: alertSound \"%@\" is not a system sound; using %@", name, Self.defaultSoundName)
            sound = NSSound(named: NSSound.Name(Self.defaultSoundName))
            soundName = Self.defaultSoundName
        }
        if sound != nil, let url = SystemSounds.url(named: soundName) { audio = AudioBox(url: url) }
        onChange?()
    }

    /// Returns true if a sound was started (or would have been, with "none"). Never blocks the main
    /// thread when the sound file was found (the normal case); otherwise NSSound plays it on main.
    @discardableResult
    func playAlert(now: Date = Date()) -> Bool {
        guard !isMuted else { return false }
        guard now.timeIntervalSince(lastPlay) >= cooldown else { return false }
        lastPlay = now
        playCount += 1
        if let audio {
            audio.play()
        } else if let sound {
            sound.stop()
            sound.play()
        }
        return true
    }

    /// A click's roar. Mute and `alertSound: none` match `playAlert`. The 3 s alert cooldown does not apply,
    /// so a click still sounds just after an alert, and one click does not swallow the next alert.
    @discardableResult
    func playClick() -> Bool {
        guard !isMuted else { return false }
        playCount += 1
        if let audio {
            audio.play()
        } else if let sound {
            sound.stop()
            sound.play()
        }
        return true
    }
}
