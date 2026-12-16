import ExpoModulesCore
import AVFoundation

// MARK: - Journal (same rule as #700)

/// The module's only output: errors go to NSLog, so they reach the device log
/// in a store build. No personal data, never a full file path.
enum TimerBeepsLog {
  static func error(_ message: @autoclosure () -> String) {
    NSLog("[TimerBeeps] %@", message())
  }
}

// MARK: - Scheduler (#715)

/// Plays the timer's beeps at the instants JS gives, so they continue while
/// the app is in the background or the phone is locked. No timer logic here:
/// a list of (instant, kind), nothing else.
///
/// The engine runs from `schedule` until the last beep has played (or
/// `cancel`): with the `audio` background mode, a running audio output is what
/// keeps the app awake between two beeps. Then the engine stops and the app
/// can be suspended. The audio session is left as the screen sets it
/// (`.playback`, mixed with others, active), never deactivated here.
final class BeepScheduler {
  static let shared = BeepScheduler()

  static let kinds = ["tick", "go", "done"]
  /// A beep due sooner than this when the engine (re)starts is dropped: a
  /// missed beep rather than a late one.
  static let lateToleranceSec = 0.05
  /// The engine stops this long after the end of the last beep.
  static let tailSec = 0.5

  /// Every state change runs on this queue.
  private let queue = DispatchQueue(label: "io.athlex.timerbeeps")
  private var engine: AVAudioEngine?
  private var players: [String: AVAudioPlayerNode] = [:]
  private var engineObserver: NSObjectProtocol?
  private var buffers: [String: AVAudioPCMBuffer] = [:]
  private var volume: Float = 1
  /// Beeps still to play, in absolute host time, sorted.
  private var pending: [(host: UInt64, kind: String)] = []
  /// Bumped at every teardown: an end timer from an older engine does nothing.
  private var generation = 0
  private var sessionObservers: [NSObjectProtocol] = []

  private init() {
    let center = NotificationCenter.default
    // Call, alarm, Siri: stop for good, nothing is replayed at the end of the
    // interruption (iOS 26 and earlier; the iOS 27 life-cycle notifications
    // are not needed while this legacy one is still posted).
    sessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
      self?.queue.async { self?.stopLocked(reason: "interruption began") }
    })
    sessionObservers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
      self?.queue.async { self?.stopLocked(reason: "media services reset") }
    })
  }

  /// Replaces any previous schedule. `atMs` counts from this call. Returns
  /// false when nothing will play (bad input, camera recording, audio error).
  func schedule(_ beeps: [Any], options: [String: Any]) -> Bool {
    let base = mach_absolute_time()
    return queue.sync { self.scheduleLocked(base: base, beeps: beeps, options: options) }
  }

  /// Stops everything; returns once no beep can play any more.
  func cancel() {
    queue.sync { self.stopLocked(reason: nil) }
  }

  // MARK: Locked (on `queue`)

  private func scheduleLocked(base: UInt64, beeps: [Any], options: [String: Any]) -> Bool {
    stopLocked(reason: nil)
    var started = false
    var thrown: Error?
    if let raised = TBCatchException({
      do { started = try self.startLocked(base: base, beeps: beeps, options: options) } catch { thrown = error }
    }) {
      TimerBeepsLog.error("schedule raised \(raised.name.rawValue): \(raised.reason ?? "")")
      stopLocked(reason: nil)
      return false
    }
    if let error = thrown {
      TimerBeepsLog.error("schedule failed: \(error)")
      stopLocked(reason: nil)
      return false
    }
    if !started { stopLocked(reason: nil) }
    return started
  }

  private func startLocked(base: UInt64, beeps: [Any], options: [String: Any]) throws -> Bool {
    let session = AVAudioSession.sharedInstance()
    // The camera module holds `.playAndRecord` while it records: never take
    // the session from it (the timer with video never schedules anyway).
    if session.category == .playAndRecord {
      TimerBeepsLog.error("schedule refused: session is playAndRecord")
      return false
    }
    let volume = (options["volume"] as? NSNumber)?.floatValue ?? 1
    guard volume.isFinite, volume > 0 else { return false }

    // The very files the screen plays (written by the screen in its cache).
    let sounds = options["sounds"] as? [String: Any] ?? [:]
    var loaded: [String: AVAudioPCMBuffer] = [:]
    for kind in Self.kinds {
      guard let uri = sounds[kind] as? String, let url = Self.fileURL(uri) else {
        TimerBeepsLog.error("schedule refused: no sound for \(kind)")
        return false
      }
      let file = try AVAudioFile(forReading: url)
      guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        TimerBeepsLog.error("schedule refused: no buffer for \(kind)")
        return false
      }
      try file.read(into: buffer)
      loaded[kind] = buffer
    }

    var entries: [(host: UInt64, kind: String)] = []
    for item in beeps {
      guard let beep = item as? [String: Any],
            let atMs = (beep["atMs"] as? NSNumber)?.doubleValue, atMs.isFinite, atMs >= 0,
            let kind = beep["kind"] as? String, loaded[kind] != nil else { continue }
      entries.append((base + AVAudioTime.hostTime(forSeconds: atMs / 1000), kind))
    }
    guard !entries.isEmpty else { return false }
    entries.sort { $0.host < $1.host }

    // Same session as the screen sets it (appliquerModeAudio): playback, so
    // the Silent switch does not mute it; mixed, so the user's music goes on.
    try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    try session.setActive(true)

    self.volume = min(volume, 1)
    buffers = loaded
    pending = entries
    return try startEngineLocked()
  }

  /// Builds and starts an engine for `pending` (also after a configuration
  /// change). Returns false when no beep is left to play.
  private func startEngineLocked() throws -> Bool {
    let engine = AVAudioEngine()
    var players: [String: AVAudioPlayerNode] = [:]
    for kind in Self.kinds {
      guard let buffer = buffers[kind] else { return false }
      let player = AVAudioPlayerNode()
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
      players[kind] = player
    }
    engine.mainMixerNode.outputVolume = volume
    engine.prepare()
    try engine.start()
    self.engine = engine
    self.players = players
    engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
      // Route or format change (headphones, Bluetooth): the engine stopped.
      // Rebuilt off the notification's queue, beeps still ahead only.
      self?.queue.async { self?.restartLocked() }
    }
    players.values.forEach { $0.play() }

    let minHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: Self.lateToleranceSec)
    pending.removeAll { $0.host < minHost }
    guard let last = pending.last, let lastBuffer = buffers[last.kind] else { return false }
    for beep in pending {
      guard let player = players[beep.kind], let buffer = buffers[beep.kind] else { continue }
      player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: beep.host), options: [], completionHandler: nil)
    }

    // Engine stopped once the last beep has played: the app can be suspended.
    let gen = generation
    let lastSec = Double(lastBuffer.frameLength) / lastBuffer.format.sampleRate
    let delay = Self.secondsUntil(last.host) + lastSec + Self.tailSec
    queue.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self = self, self.generation == gen else { return }
      self.stopLocked(reason: nil)
    }
    return true
  }

  private func restartLocked() {
    guard engine != nil, !pending.isEmpty else { return }
    teardownEngineLocked()
    var started = false
    var thrown: Error?
    if let raised = TBCatchException({
      do { started = try self.startEngineLocked() } catch { thrown = error }
    }) {
      TimerBeepsLog.error("restart raised \(raised.name.rawValue): \(raised.reason ?? "")")
    } else if let error = thrown {
      TimerBeepsLog.error("restart failed: \(error)")
    }
    if !started { stopLocked(reason: nil) }
  }

  /// Stops for good: no beep left, engine stopped, session left as is.
  private func stopLocked(reason: String?) {
    if let reason = reason, engine != nil { TimerBeepsLog.error("stopped: \(reason)") }
    pending = []
    buffers = [:]
    teardownEngineLocked()
  }

  private func teardownEngineLocked() {
    generation += 1
    if let observer = engineObserver {
      NotificationCenter.default.removeObserver(observer)
      engineObserver = nil
    }
    guard let engine = engine else { return }
    let players = self.players
    self.engine = nil
    self.players = [:]
    // player.stop() clears every scheduled buffer: nothing plays after this.
    if let raised = TBCatchException({
      players.values.forEach { $0.stop() }
      engine.stop()
    }) {
      TimerBeepsLog.error("stop raised \(raised.name.rawValue): \(raised.reason ?? "")")
    }
  }

  private static func fileURL(_ uri: String) -> URL? {
    uri.hasPrefix("file:") ? URL(string: uri) : URL(fileURLWithPath: uri)
  }

  private static func secondsUntil(_ host: UInt64) -> Double {
    let now = mach_absolute_time()
    return host > now ? AVAudioTime.seconds(forHostTime: host - now) : 0
  }
}

// MARK: - Expo Module

public class TimerBeepsModule: Module {
  public func definition() -> ModuleDefinition {
    Name("TimerBeeps")

    Function("schedule") { (beeps: [Any], options: [String: Any]) -> Bool in
      BeepScheduler.shared.schedule(beeps, options: options)
    }

    Function("cancel") {
      BeepScheduler.shared.cancel()
    }

    OnDestroy {
      BeepScheduler.shared.cancel()
    }
  }
}
