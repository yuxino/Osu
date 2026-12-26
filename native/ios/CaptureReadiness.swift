import Foundation

// Live, authenticated transport evidence only. A saved diagnostic snapshot is never input.
struct CaptureReadiness {
  enum State: String {
    case idle, preparing, needsBroadcast, connecting, waitingForAudio, silent, receiving, paused, lost, stopped
    var message: String {
      switch self {
      case .idle: return L10n.text("autoReady")
      case .preparing: return L10n.text("preparingCapture")
      case .needsBroadcast: return L10n.text("captureNotStarted")
      case .connecting: return L10n.text("audioConnecting")
      case .waitingForAudio: return L10n.text("audioWaiting")
      case .silent: return L10n.text("audioSilent")
      case .receiving: return L10n.text("audioReceiving")
      case .paused: return L10n.text("audioPaused")
      case .lost: return L10n.text("audioLost")
      case .stopped: return L10n.text("audioStopped")
      }
    }
  }
  private var started = false, ready = false, connecting = false, paused = false, ended = false
  private(set) var connected = false
  private var lastPacket: TimeInterval?, lastAudio: TimeInterval?, lastSound: TimeInterval?
  mutating func start() { self = Self(); started = true }
  mutating func receiverReady() { ready = true }
  mutating func connectionStarted() { connecting = true }
  mutating func connectionReady(at time: TimeInterval) { connected = true; connecting = false; lastPacket = time }
  mutating func heartbeat(at time: TimeInterval) { guard connected else { return }; lastPacket = time }
  mutating func setPaused(_ value: Bool, at time: TimeInterval) { paused = value; heartbeat(at: time) }
  mutating func audio(peak: Double, at time: TimeInterval) {
    guard connected else { return }
    lastAudio = time; lastPacket = time
    if peak > 0.001 { lastSound = time }
  }
  mutating func stop() { started = false; connected = false; ended = true }
  func state(at time: TimeInterval) -> State {
    guard started else { return ended ? .stopped : .idle }
    guard connected else { return connecting ? .connecting : (ready ? .needsBroadcast : .preparing) }
    guard let lastPacket, time - lastPacket <= 6 else { return .lost }
    if paused { return .paused }
    guard let lastAudio, time - lastAudio <= 5 else { return .waitingForAudio }
    if let lastSound, time - lastSound <= 4 { return .receiving }
    return .silent
  }
}
