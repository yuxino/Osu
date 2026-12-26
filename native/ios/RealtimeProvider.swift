import Foundation

// Wire contracts ported from Mimi 9ac01b9, MIT, Copyright (c) 2026 yuxino.
// shared/mimi-runtime/src/core/protocols/realtime/{openai_realtime,gemini_live}.rs
// Keep only transcripts, categorical failures and lifecycle events. In particular,
// never pass server audio, error descriptions or credentials to the UI or logs.
enum RealtimeProvider {
  typealias Failure = RealtimeFailure
  typealias Object = [String: Any]
  enum Event: Equatable {
    case ready, closed, turnComplete, interrupted, goAway
    case source(String, UInt64), translation(String, UInt64)
    case alibaba(AlibabaProtocol.Event)
  }
  static let transcriptionModel = "gpt-realtime-whisper"
  static let maximumMessageSize = 1_048_576

  static func request(engine: SubtitleEngine, key: String) throws -> URLRequest {
    guard !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
      throw Failure.authentication
    }
    let endpoint: URL
    switch engine {
    case .apple: throw Failure.invalidConfiguration
    case .alibaba: endpoint = AlibabaProtocol.endpoint
    case .openAI: endpoint = URL(string: "wss://api.openai.com/v1/realtime/translations?model=\(engine.model)")!
    case .gemini: endpoint = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    }
    var request = URLRequest(url: endpoint)
    if engine == .gemini { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
    else { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
    return request
  }

  static func setup(engine: SubtitleEngine, source: String, target: String) throws -> String {
    guard engine.valid(source: source, target: target) else { throw Failure.invalidConfiguration }
    switch engine {
    case .apple: throw Failure.invalidConfiguration
    case .alibaba: return try AlibabaProtocol.setup(source: source, target: target)
    case .openAI:
      return try AlibabaProtocol.json([
        "type": "session.update", "event_id": UUID().uuidString,
        "session": ["audio": ["input": ["transcription": ["model": transcriptionModel]],
                                "output": ["language": target]] as Object]
      ])
    case .gemini:
      let language = ["zh": "zh-Hans", "zh_tw": "zh-Hant", "tl": "fil"][target] ?? target
      let translation: Object = ["targetLanguageCode": language, "echoTargetLanguage": true]
      let generation: Object = ["responseModalities": ["AUDIO"], "translationConfig": translation]
      return try AlibabaProtocol.json(["setup": [
        "model": "models/" + engine.model, "generationConfig": generation,
        "inputAudioTranscription": Object(), "outputAudioTranscription": Object()
      ] as Object])
    }
  }

  static func audio(engine: SubtitleEngine, frame: Data) throws -> String {
    switch engine {
    case .apple: throw Failure.invalidConfiguration
    case .alibaba: return try AlibabaProtocol.audio(frame)
    case .openAI:
      guard frame.count == 9600 else { throw Failure.oversized }
      return try AlibabaProtocol.json(["type": "session.input_audio_buffer.append", "audio": frame.base64EncodedString()])
    case .gemini:
      guard frame.count == 3200 else { throw Failure.oversized }
      return try AlibabaProtocol.json(["realtimeInput": ["audio": [
        "mimeType": "audio/pcm;rate=16000", "data": frame.base64EncodedString()
      ]]])
    }
  }

  static func finish(engine: SubtitleEngine) throws -> String {
    switch engine {
    case .apple: throw Failure.invalidConfiguration
    case .alibaba: return try AlibabaProtocol.finish()
    case .openAI: return try AlibabaProtocol.json(["type": "session.close"])
    case .gemini: return try AlibabaProtocol.json(["realtimeInput": ["audioStreamEnd": true]])
    }
  }

  static func events(_ data: Data, engine: SubtitleEngine, target: String) throws -> [Event] {
    if engine == .alibaba {
      switch try AlibabaProtocol.decode(data) {
      case .ready: return [.ready]
      case .finished: return [.closed]
      case .failure(let failure): throw failure
      case let event: return [.alibaba(event)]
      }
    }
    guard data.count <= maximumMessageSize else { throw Failure.oversized }
    guard let object = try? JSONSerialization.jsonObject(with: data) as? Object, !object.isEmpty else { throw Failure.invalidEvent }
    if let error = object["error"] as? Object { throw classify(error) }
    if object["error"] != nil { throw Failure.service }
    switch engine {
    case .openAI: return try openAIEvents(object, target: target)
    case .gemini: return try geminiEvents(object)
    default: throw Failure.invalidConfiguration
    }
  }

  private static func text(_ value: Any?) throws -> String {
    guard let text = value as? String else { throw Failure.invalidEvent }
    guard text.utf8.count <= 16_384 else { throw Failure.oversized }
    return text // A single space is a meaningful transcript increment.
  }

  private static func openAIEvents(_ object: Object, target: String) throws -> [Event] {
    guard let type = object["type"] as? String, !type.isEmpty else { throw Failure.invalidEvent }
    let elapsed = (object["elapsed_ms"] as? NSNumber).flatMap { UInt64($0.stringValue) } ?? .max
    switch type {
    case "session.updated":
      guard let session = object["session"] as? Object, let audio = session["audio"] as? Object,
            let input = audio["input"] as? Object, let transcription = input["transcription"] as? Object,
            transcription["model"] as? String == transcriptionModel,
            let output = audio["output"] as? Object, output["language"] as? String == target else {
        throw Failure.invalidConfiguration
      }
      return [.ready]
    case "session.input_transcript.delta": return [.source(try text(object["delta"]), elapsed)]
    case "session.output_transcript.delta": return [.translation(try text(object["delta"]), elapsed)]
    case "session.closed": return [.closed]
    default: return []
    }
  }

  private static func geminiEvents(_ object: Object) throws -> [Event] {
    if object["setupComplete"] is Object { return [.ready] }
    if object["goAway"] != nil { return [.goAway] }
    guard let content = object["serverContent"] as? Object else { return [] }
    var events: [Event] = []
    for field in ["inputTranscription", "outputTranscription"] {
      guard let value = content[field], !(value is NSNull) else { continue }
      guard let entry = value as? Object else { throw Failure.invalidEvent }
      if entry["text"] is NSNull { continue }
      let delta = try text(entry["text"])
      if !delta.isEmpty {
        events.append(field == "inputTranscription" ? .source(delta, .max) : .translation(delta, .max))
      }
    }
    if content["interrupted"] as? Bool == true { events.append(.interrupted) }
    if content["turnComplete"] as? Bool == true { events.append(.turnComplete) }
    return events
  }

  private static func classify(_ error: Object) -> Failure {
    let status = error["code"] as? Int
    let labels = [error["code"], error["type"], error["status"]].compactMap { ($0 as? String)?.lowercased() }
    if status == 401 || status == 403 || labels.contains(where: ["invalid_api_key", "authentication_error", "permission_denied", "unauthenticated", "invalid_authentication"].contains) { return .authentication }
    if status == 429 || labels.contains(where: ["insufficient_quota", "rate_limit_exceeded", "rate_limit_error", "resource_exhausted"].contains) { return .quota }
    if labels.contains("session_expired") || labels.contains("unavailable") || status == 503 { return .transport }
    return .service
  }
}

// The receiver always supplies 16 kHz mono signed little-endian PCM. Buffer at
// most one unfinished frame after each send; no partial frame crosses a socket.
struct RealtimeAudioFramer {
  private var pending = Data()
  private var previous: Int32?
  mutating func append(_ data: Data, engine: SubtitleEngine) -> [Data] {
    guard !data.isEmpty, data.count.isMultiple(of: 2) else { return [] }
    if engine == .alibaba { return [data] }
    let bytes = engine == .openAI ? 6400 : 3200
    pending.append(data)
    var frames: [Data] = []
    while pending.count >= bytes {
      let frame = pending.prefix(bytes)
      frames.append(engine == .openAI ? upsample(frame) : Data(frame))
      pending.removeFirst(bytes)
    }
    return frames
  }
  mutating func finish(engine: SubtitleEngine) -> Data? {
    guard !pending.isEmpty else { return nil }
    let bytes = engine == .openAI ? 6400 : 3200
    return append(Data(repeating: 0, count: bytes - pending.count), engine: engine).first
  }

  // 3:2 linear interpolation delayed by 1/3 input sample. Carry the preceding
  // sample across frames so an arbitrary ReplayKit split cannot change the PCM.
  private mutating func upsample(_ frame: Data) -> Data {
    var output = Data(count: 9600)
    frame.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
        let samples = bytes.bindMemory(to: Int16.self)
        var j = 0
        for i in stride(from: 0, to: frame.count, by: 4) {
          let a = Int32(Int16(littleEndian: input.loadUnaligned(fromByteOffset: i, as: Int16.self)))
          let b = Int32(Int16(littleEndian: input.loadUnaligned(fromByteOffset: i + 2, as: Int16.self)))
          samples[j] = Int16(((previous ?? a) + 2 * a) / 3).littleEndian
          samples[j + 1] = Int16((2 * a + b) / 3).littleEndian
          samples[j + 2] = Int16(b).littleEndian
          previous = b; j += 3
        }
      }
    }
    return output
  }
}
