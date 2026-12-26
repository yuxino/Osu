import Foundation

// Entirely in memory. The production client, framing, event decoder and Rust
// committer run unchanged. No microphone, Keychain or network is involved.
@MainActor enum RealtimeProviderFixture {
  private typealias Object = [String: Any]
  private static let key = "fixture-only-token"

  private final class Socket: RealtimeSocket {
    var sent: [Object] = []
    var inbound: [Data] = []
    var receiver: CheckedContinuation<Data, Error>?
    var closed = false
    func send(_ text: String) async throws {
      guard !closed, !text.contains(RealtimeProviderFixture.key),
            let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
      else { throw RealtimeFailure.invalidEvent }
      sent.append(message)
    }
    func push(_ object: Object) throws {
      let data = try JSONSerialization.data(withJSONObject: object)
      if let receiver { self.receiver = nil; receiver.resume(returning: data) }
      else { inbound.append(data) }
    }
    func receive() async throws -> Data {
      guard !closed else { throw RealtimeFailure.transport }
      if !inbound.isEmpty { return inbound.removeFirst() }
      return try await withCheckedThrowingContinuation { receiver = $0 }
    }
    func ping() async throws {}
    func close() {
      closed = true
      let waiting = receiver; receiver = nil
      waiting?.resume(throwing: RealtimeFailure.transport)
    }
  }
  private struct Failure: Error { let reason: String }
  private static func require(_ ok: Bool, _ reason: String) throws {
    if !ok { throw Failure(reason: reason) }
  }
  private static func wait(_ reason: String, until: () -> Bool) async throws {
    for _ in 0..<300 {
      if until() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw Failure(reason: reason)
  }
  static func run(completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      do {
        try checkContracts()
        for engine in [SubtitleEngine.openAI, .gemini] {
          try await session(engine)
          try await unconfirmedClose(engine)
        }
        completion(true, "openai_gemini_headers_framing_rust_pairing_quiet_tail_restart")
      } catch let failure as Failure { completion(false, failure.reason) }
      catch { completion(false, "unexpected_provider_fixture_error") }
    }
  }

  private static func checkContracts() throws {
    try require(SubtitleEngine.openAI.targets.count == 13 && SubtitleEngine.gemini.targets.count == 78, "catalog")
    for engine in [SubtitleEngine.openAI, .gemini] {
      let request = try RealtimeProvider.request(engine: engine, key: key)
      let gemini = engine == .gemini
      try require(request.url?.scheme == "wss" && request.url?.absoluteString.contains(key) == false &&
                  request.url?.host == (gemini ? "generativelanguage.googleapis.com" : "api.openai.com") &&
                  request.value(forHTTPHeaderField: gemini ? "x-goog-api-key" : "Authorization") == (gemini ? key : "Bearer " + key), "unsafe_handshake")
      try require(!engine.valid(source: "ja", target: "zh") && !engine.valid(source: "auto", target: ""), "invalid_languages")
      let input = Data((0..<13_240).map { UInt8(truncatingIfNeeded: $0) })
      var whole = RealtimeAudioFramer(), split = RealtimeAudioFramer()
      let expected = whole.append(input, engine: engine)
      var actual = split.append(input.prefix(146), engine: engine)
      actual += split.append(input.dropFirst(146), engine: engine)
      let tail = split.finish(engine: engine)
      try require(actual == expected && actual.count == (gemini ? 4 : 2) &&
                  tail == whole.finish(engine: engine) && tail?.count == (gemini ? 3200 : 9600) &&
                  tail?.suffix(100).allSatisfy({ $0 == 0 }) == true && split.finish(engine: engine) == nil, "split_frame")
    }
    let bad = try JSONSerialization.data(withJSONObject: ["error": ["code": 403, "message": key], "setupComplete": Object()] as Object)
    do {
      _ = try RealtimeProvider.events(bad, engine: .gemini, target: "zh")
      throw Failure(reason: "error_hidden_by_setup")
    } catch RealtimeFailure.authentication {}
    let event = Data(#"{"type":"session.input_transcript.delta","delta":" "}"#.utf8)
    try require(try RealtimeProvider.events(event, engine: .openAI, target: "zh") == [.source(" ", .max)], "lost_space")
    let setup = try RealtimeProvider.setup(engine: .gemini, source: "auto", target: "zh_tw")
    try require(setup.contains("zh-Hant") && !setup.contains("zh_tw"), "traditional_language")
  }

  private static func acknowledge(_ socket: Socket, engine: SubtitleEngine) throws {
    let setup = socket.sent[0]
    if engine == .openAI {
      try require(setup["type"] as? String == "session.update" && setup["session"] != nil, "openai_setup")
      try socket.push(["type": "session.updated", "session": setup["session"]!])
    } else {
      let body = setup["setup"] as? Object
      let config = body?["generationConfig"] as? Object
      let translation = config?["translationConfig"] as? Object
      try require(body?["model"] as? String == "models/gemini-4-live-translate" &&
                  body?["inputAudioTranscription"] != nil && body?["outputAudioTranscription"] != nil &&
                  translation?["targetLanguageCode"] as? String == "zh-Hans" &&
                  translation?["echoTargetLanguage"] as? Bool == true, "gemini_setup")
      try socket.push(["setupComplete": Object()])
    }
  }

  private static func session(_ engine: SubtitleEngine) async throws {
    let socket = Socket()
    let client = RealtimeClient(engine: engine, factory: { _ in socket })
    defer { client.stop() }
    var ready = false, confirmed: Bool?
    var source = [(String, String)](), translation = [(String, String)]()
    client.onReady = { ready = true }
    client.onSource = { if $2 { source.append(($0, $1)) } }
    client.onTranslation = { if $2 { translation.append(($0, $1)) } }
    try client.start(key: key, source: "auto", target: "zh")
    let frameSize = engine == .openAI ? 6400 : 3200
    client.append(Data(repeating: 9, count: frameSize + 18))
    try await wait("missing_setup") { !socket.sent.isEmpty }
    try require(socket.sent.count == 1 && !ready, "audio_before_ready")
    try acknowledge(socket, engine: engine)
    try await wait("missing_audio") { ready && socket.sent.count == 2 }
    if engine == .gemini {
      try socket.push(["serverContent": ["inputTranscription": ["text": "first"], "outputTranscription": ["text": "第一句"]]])
      try await wait("quiet_commit") { translation.count == 1 }
      try require(source.first?.0 == "first" && translation.first?.0 == "第一句", "quiet_pair")
      source.removeAll(); translation.removeAll()
    }
    client.finish { confirmed = $0 }
    client.append(Data(repeating: 8, count: frameSize))
    try await wait("missing_close") { socket.sent.count >= 4 }
    try require(socket.sent.count == 4 && confirmed == nil, "premature_finish")
    for i in 1...2 {
      let message = socket.sent[i]
      let audio = (message["realtimeInput"] as? Object)?["audio"] as? Object
      let encoded = engine == .openAI ? message["audio"] : audio?["data"]
      guard let string = encoded as? String, let data = Data(base64Encoded: string) else { throw Failure(reason: "invalid_audio") }
      let payload = engine == .openAI ? 9600 : 3200
      try require(data.count == payload && data.prefix(20).allSatisfy { $0 == 9 || i == 2 && $0 == 0 } &&
                  (i == 1 || data.suffix(100).allSatisfy { $0 == 0 }), "padded_audio")
      try require(engine == .openAI ? message["type"] as? String == "session.input_audio_buffer.append" :
                  audio?["mimeType"] as? String == "audio/pcm;rate=16000", "audio_format")
    }
    if engine == .openAI {
      try require(socket.sent.last?["type"] as? String == "session.close", "missing_session_close")
      for text in ["hello", " ", "world"] {
        try socket.push(["type": "session.input_transcript.delta", "delta": text, "elapsed_ms": 1200])
      }
      try socket.push(["type": "session.output_transcript.delta", "delta": "你好世界", "elapsed_ms": 1200])
      try socket.push(["type": "session.closed"])
    } else {
      try require((socket.sent.last?["realtimeInput"] as? Object)?["audioStreamEnd"] as? Bool == true, "missing_stream_end")
      try socket.push(["serverContent": ["inputTranscription": ["text": "hello world"], "turnComplete": true] as Object])
      try await Task.sleep(nanoseconds: 80_000_000)
      try require(confirmed == nil, "turn_lost_tail")
      try socket.push(["serverContent": ["outputTranscription": ["text": "你好世界"]]])
    }
    try await wait("missing_finish_ack") { confirmed != nil }
    try require(confirmed == true && socket.closed && source.count == 1 && translation.count == 1 &&
                source[0].0 == "hello world" && translation[0].0 == "你好世界" && source[0].1 == translation[0].1, "rust_final_pair")
  }

  private static func unconfirmedClose(_ engine: SubtitleEngine) async throws {
    let old = Socket(), fresh = Socket()
    var sockets = [old, fresh]
    let client = RealtimeClient(engine: engine, factory: { _ in sockets.removeFirst() })
    defer { client.stop() }
    var ready = false, result: Bool?
    client.onReady = { ready = true }
    try client.start(key: key, source: "auto", target: "zh")
    try await wait("old_setup") { old.sent.count == 1 }
    try acknowledge(old, engine: engine)
    try await wait("old_ready") { ready }
    client.append(Data([1, 2]))
    await Task.yield()
    ready = false
    try client.start(key: key, source: "auto", target: "zh")
    try await wait("new_setup") { fresh.sent.count == 1 }
    try acknowledge(fresh, engine: engine)
    try await wait("new_ready") { ready }
    client.finish { result = $0 }
    try await wait("new_close") { fresh.sent.count >= 2 }
    try require(old.closed && fresh.sent.count == 2, "frame_survived_restart")
    fresh.close()
    try await wait("unconfirmed_not_closed") { result != nil }
    try require(result == false, "transport_close_as_ack")
  }
}
