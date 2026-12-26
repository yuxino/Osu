import Foundation

enum AlibabaProtocol {
  static let endpoint = URL(string: "wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=\(SubtitleEngine.alibaba.model)")!
  static let sources = ["auto", "zh", "en", "ja", "ko"]
  static let targets = ["zh", "en", "ja"]
  typealias Failure = RealtimeFailure
  enum Event: Equatable {
    case ready, finished, ignored
    case itemCreated(String, previousID: String)
    case source(String, String, Bool)
    case translation(String, String, Bool, itemID: String)
    case failure(Failure)
  }
  static func valid(source: String, target: String) -> Bool { sources.contains(source) && targets.contains(target) && source != target }
  static func json(_ object: [String: Any]) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) }
  static func setup(source: String, target: String) throws -> String {
    guard valid(source: source, target: target) else { throw Failure.invalidConfiguration }
    var transcription: [String: Any] = ["model": "qwen3-asr-flash-realtime"]
    if source != "auto" { transcription["language"] = source }
    return try json(["event_id": UUID().uuidString, "type": "session.update", "session": ["modalities": ["text"], "sample_rate": 16000, "input_audio_format": "pcm", "input_audio_transcription": transcription, "translation": ["language": target]]])
  }
  static func finish() throws -> String { try json(["event_id": UUID().uuidString, "type": "session.finish"]) }
  static func audio(_ data: Data) throws -> String {
    guard !data.isEmpty, data.count <= 32768, data.count % 2 == 0 else { throw Failure.oversized }
    return try json(["event_id": UUID().uuidString, "type": "input_audio_buffer.append", "audio": data.base64EncodedString()])
  }
  static func decode(_ data: Data) throws -> Event {
    guard data.count <= 131072 else { throw Failure.oversized }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = object["type"] as? String else { throw Failure.invalidEvent }
    func text(_ key: String) throws -> String {
      let value = object[key] as? String ?? ""
      guard value.utf8.count <= 16384 else { throw Failure.oversized }
      return value
    }
    func identifier(_ key: String) throws -> String {
      let nested = key == "item_id" ? (object["item"] as? [String: Any])?["id"] : nil
      let value = object[key] as? String ?? nested as? String ?? ""
      guard value.utf8.count <= 128 else { throw Failure.oversized }
      return value
    }
    func combined() throws -> String {
      let value = try text("text") + text("stash")
      guard value.utf8.count <= 16384 else { throw Failure.oversized }
      return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    switch type {
    case "session.updated": return .ready
    case "session.finished": return .finished
    case "conversation.item.created": return .itemCreated(try identifier("item_id"), previousID: try identifier("previous_item_id"))
    case "conversation.item.input_audio_transcription.text": return .source(try combined(), try identifier("item_id"), false)
    case "conversation.item.input_audio_transcription.completed": return .source(try text("transcript"), try identifier("item_id"), true)
    case "response.text.text", "response.audio_transcript.text": return .translation(try combined(), try identifier("response_id"), false, itemID: try identifier("item_id"))
    case "response.text.done": return .translation(try text("text"), try identifier("response_id"), true, itemID: try identifier("item_id"))
    case "response.audio_transcript.done": return .translation(try text("transcript"), try identifier("response_id"), true, itemID: try identifier("item_id"))
    case "error", "conversation.item.input_audio_transcription.failed":
      let code = (object["error"] as? [String: Any])?["code"] as? String ?? ""
      if ["invalid_api_key", "InvalidApiKey", "Unauthorized", "AuthenticationError"].contains(code) { return .failure(.authentication) }
      if ["insufficient_quota", "Throttling", "RateLimitExceeded", "rate_limit_exceeded"].contains(code) { return .failure(.quota) }
      return .failure(.service) // Never expose arbitrary upstream messages or error codes.
    default: return .ignored
    }
  }
}

// Swift adaptation of Mimi's shared/mimi-core/src/live_pair_aligner.rs
// (yuxino/Mimi@cb5e69e, MIT, Copyright (c) 2026 yuxino). Keep only IDs.
// An output item answers previous_item_id. The request's response_id is a
// separate namespace and is never evidence that two captions belong together.
struct LivePairAligner {
  private var links: [(item: String, source: String)] = []

  mutating func created(itemID: String, previousID: String) {
    guard !itemID.isEmpty, !previousID.isEmpty, itemID != previousID else { return }
    links.removeAll { $0.item == itemID }
    links.append((itemID, previousID))
    if links.count > 64 { links.removeFirst() }
  }

  mutating func sourceID(_ itemID: String) -> String {
    // A new input may itself have followed another conversation item.
    links.removeAll { $0.item == itemID }
    return itemID.isEmpty ? "" : "source:" + itemID
  }

  func translationID(itemID: String, responseID: String) -> String? {
    if itemID.isEmpty { return responseID.isEmpty ? "" : "response:" + responseID }
    // An unknown or evicted output must not replace a newer sentence.
    guard let source = links.last(where: { $0.item == itemID })?.source else { return nil }
    return "source:" + source
  }
}
