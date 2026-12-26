import Foundation

enum SubtitleEngine: String, CaseIterable {
  case apple, alibaba, openAI = "openai", gemini
  var isCloud: Bool { self != .apple }
  var displayName: String {
    switch self {
    case .apple: return L10n.text("appleLocal")
    case .alibaba: return L10n.text("alibaba")
    case .openAI: return "OpenAI"
    case .gemini: return "Gemini"
    }
  }
  var model: String {
    switch self {
    case .apple: return "Apple"
    case .alibaba: return "qwen3.5-livetranslate-flash-realtime"
    case .openAI: return "gpt-realtime-translate"
    case .gemini: return "gemini-4-live-translate"
    }
  }
  var sources: [String] {
    switch self {
    case .apple: return [] // Determined on the device.
    case .alibaba: return AlibabaProtocol.sources
    case .openAI, .gemini: return ["auto"]
    }
  }
  // Mimi 9ac01b9, shared/mimi-runtime/src/core/protocols/realtime.
  // Keep the translation catalog independent of generic ASR language lists.
  var targets: [String] {
    switch self {
    case .apple: return []
    case .alibaba: return AlibabaProtocol.targets
    case .openAI: return ["zh", "en", "ja", "ko", "ru", "es", "fr", "pt", "de", "it", "vi", "id", "hi"]
    case .gemini: return [
      "zh", "en", "ja", "zh_tw", "ko", "ru", "es", "fr", "de", "it", "th", "vi", "id", "ms", "ar",
      "hi", "he", "ur", "bn", "pl", "nl", "tr", "km", "cs", "sv", "hu", "da", "fi", "tl", "fa", "af",
      "ak", "sq", "am", "hy", "az", "eu", "be", "bg", "my", "ca", "hr", "et", "gl", "ka", "el", "gu",
      "ha", "is", "jv", "kn", "kk", "rw", "lo", "lv", "lt", "mk", "ml", "mr", "mn", "ne", "no",
      "pt-BR", "pt-PT", "pa", "ro", "sr", "sd", "si", "sk", "sl", "su", "sw", "ta", "te", "uk", "uz", "zu"
    ]
    }
  }
  func valid(source: String, target: String) -> Bool {
    if self == .apple { return !source.isEmpty && source != "auto" && source != target }
    return sources.contains(source) && targets.contains(target) && source != target
  }
}

enum RealtimeFailure: Int, Error { case invalidConfiguration = 1, invalidEvent, oversized, authentication, quota, service, timeout, transport, overload }

// Realtime captions must never die because a handshake was slow. The queue
// holds the newest two seconds of PCM; overflow drops the oldest audio (it has
// already played) instead of failing the session.
struct BoundedAudioQueue {
  static let capacity = 64000
  private(set) var bytes = 0
  private var chunks: [Data] = []
  mutating func append(_ data: Data) {
    guard !data.isEmpty, data.count % 2 == 0, data.count <= 32768, data.count <= Self.capacity else { return }
    chunks.append(data); bytes += data.count
    while bytes > Self.capacity, !chunks.isEmpty {
      bytes -= chunks.removeFirst().count
    }
    while chunks.count > 256, !chunks.isEmpty {
      bytes -= chunks.removeFirst().count
    }
  }
  mutating func next() -> Data? { guard !chunks.isEmpty else { return nil }; let data = chunks.removeFirst(); bytes -= data.count; return data }
  mutating func clear() { chunks.removeAll(); bytes = 0 }
}

struct CloudPreviewGate {
  private var finals: [String] = []
  mutating func accept(id: String, final: Bool) -> Bool {
    guard !id.isEmpty else { return true }
    guard !finals.contains(id) else { return false }
    if final { finals.append(id); if finals.count > 32 { finals.removeFirst() } }
    return true
  }
}
