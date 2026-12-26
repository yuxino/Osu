import Foundation

// Injectable only in source-level tests; production always constructs the fixed TLS endpoint.
@MainActor protocol RealtimeSocket: AnyObject {
  func send(_ text: String) async throws
  func receive() async throws -> Data
  func ping() async throws
  func close()
}
// A custom Gemini key header must never follow a redirect to a different host.
private final class NoRealtimeRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

@MainActor private final class ProviderSocket: RealtimeSocket {
  private let session: URLSession
  private let task: URLSessionWebSocketTask
  init(request: URLRequest) {
    let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 15; config.urlCache = nil; config.httpCookieStorage = nil
    session = URLSession(configuration: config, delegate: NoRealtimeRedirects(), delegateQueue: nil)
    task = session.webSocketTask(with: request)
    task.maximumMessageSize = RealtimeProvider.maximumMessageSize
    task.resume()
  }
  private var failure: RealtimeFailure {
    switch (task.response as? HTTPURLResponse)?.statusCode {
    case 401, 403: return .authentication
    case 429: return .quota
    case 400, 404: return .invalidConfiguration
    default: return .transport
    }
  }
  func send(_ text: String) async throws {
    do { try await task.send(.string(text)) } catch { throw failure }
  }
  func receive() async throws -> Data {
    let message: URLSessionWebSocketTask.Message
    do { message = try await task.receive() } catch { throw failure }
    switch message {
    case .string(let text): return Data(text.utf8)
    case .data(let data): return data
    @unknown default: throw RealtimeFailure.invalidEvent
    }
  }
  func ping() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      task.sendPing { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
    }
  }
  func close() { task.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel() }
}

@MainActor final class RealtimeClient {
  var onReady: (() -> Void)?
  var onSource: ((String, String, Bool) -> Void)?
  var onTranslation: ((String, String, Bool) -> Void)?
  var onFailure: ((RealtimeFailure) -> Void)?
  var onMetric: ((Int) -> Void)?
  private var socket: RealtimeSocket?
  private let engine: SubtitleEngine
  private let factory: ((String) -> RealtimeSocket)?
  private var framer = RealtimeAudioFramer()
  private var captions: MimiCaptionCore?
  private var streamID = 0
  private var settleWork: Task<Void, Never>?
  private var geminiTurn: UInt64?
  private var finalTurn = false
  private var receiveWork: Task<Void, Never>?, sendWork: Task<Void, Never>?, healthWork: Task<Void, Never>?
  private var generation = 0
  private var ready = false, active = false, sending = false
  private var queue = BoundedAudioQueue()
  private var setupAt = Date(), sendAt: Date?, pingAt: Date?, lastPing = Date()
  private var finishRequested = false, finishSent = false
  private var finishAt: Date?
  private var finishCompletion: ((Bool) -> Void)?
  private var sourceGate = CloudPreviewGate(), translationGate = CloudPreviewGate()
  private var aligner = LivePairAligner()
  init(engine: SubtitleEngine = .alibaba, factory: ((String) -> RealtimeSocket)? = nil) {
    self.engine = engine
    self.factory = factory
  }
  func start(key: String, source: String, target: String) throws {
    stop()
    let setup = try RealtimeProvider.setup(engine: engine, source: source, target: target)
    let request = try RealtimeProvider.request(engine: engine, key: key)
    resetCaptions()
    active = true; generation += 1; let epoch = generation; setupAt = Date(); lastPing = Date()
    sourceGate = CloudPreviewGate(); translationGate = CloudPreviewGate()
    let socket = factory?(key) ?? ProviderSocket(request: request); self.socket = socket
    receiveWork = Task { [weak self] in
      do {
        try await socket.send(setup)
        while !Task.isCancelled {
          let data = try await socket.receive()
          guard let self, self.active, self.generation == epoch else { return }
          for event in try RealtimeProvider.events(data, engine: self.engine, target: target) {
            guard self.active, self.generation == epoch else { return }
            try self.handle(event)
          }
        }
      } catch { guard let self, self.generation == epoch, self.active else { return }; self.fail((error as? RealtimeFailure) ?? .transport) }
    }
    healthWork = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard let self, self.active, self.generation == epoch, !Task.isCancelled else { return }
        let now = Date()
        if self.finishAt.map({ now.timeIntervalSince($0) >= 8 }) == true { self.completeFinish(false); return }
        if (!self.ready && now.timeIntervalSince(self.setupAt) > 15) || self.sendAt.map({ now.timeIntervalSince($0) > 5 }) == true || self.pingAt.map({ now.timeIntervalSince($0) > 5 }) == true { self.fail(.timeout); return }
        if self.ready && self.pingAt == nil && now.timeIntervalSince(self.lastPing) >= 10 {
          self.pingAt = now; self.lastPing = now
          Task { [weak self] in
            do { try await socket.ping(); guard let self, self.generation == epoch else { return }; self.pingAt = nil }
            catch { guard let self, self.generation == epoch, self.active else { return }; self.fail(.transport) }
          }
        }
      }
    }
  }
  private var nowMS: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
  private func resetCaptions() {
    settleWork?.cancel(); settleWork = nil
    geminiTurn = nil; finalTurn = false; streamID += 1
    switch engine {
    case .openAI: captions = MimiCaptionCore(mode: .openAI)
    case .gemini: captions = MimiCaptionCore(mode: .gemini)
    default: captions = nil
    }
  }
  private func emit(_ lines: [MimiCaptionCore.Line]) {
    let epoch = generation
    for line in lines {
      let id = String(streamID) + ":" + line.id
      if let source = line.source { onSource?(source, id, line.final) }
      guard active, generation == epoch else { return }
      if let translation = line.translation { onTranslation?(translation, id, line.final) }
      guard active, generation == epoch else { return }
    }
  }
  private func handle(_ event: RealtimeProvider.Event) throws {
    let epoch = generation
    switch event {
    case .ready:
      if !ready { ready = true; onReady?(); flush() }
    case .closed:
      guard finishSent else { throw RealtimeFailure.transport }
      if let captions { emit(captions.finish()) }
      if generation == epoch { completeFinish(true) }
    case .goAway:
      if !finishRequested { throw RealtimeFailure.transport }
    case .alibaba(let value):
      guard ready else { return }
      switch value {
      case .itemCreated(let itemID, let previousID):
        aligner.created(itemID: itemID, previousID: previousID)
      case .source(let text, let itemID, let final):
        let id = aligner.sourceID(itemID)
        if sourceGate.accept(id: id, final: final) && !text.isEmpty { onSource?(text, id, final) }
      case .translation(let text, let responseID, let final, let itemID):
        guard let id = aligner.translationID(itemID: itemID, responseID: responseID) else { return }
        if translationGate.accept(id: id, final: final) && !text.isEmpty { onTranslation?(text, id, final) }
      default: break
      }
    case .interrupted: resetCaptions()
    case .source, .translation, .turnComplete:
      guard ready, let captions else { throw RealtimeFailure.invalidEvent }
      let now = nowMS
      switch event {
      case .source(let text, let elapsed):
        emit(captions.source(text, elapsedMS: engine == .gemini ? now : elapsed))
      case .translation(let text, let elapsed):
        emit(captions.translation(text, elapsedMS: engine == .gemini ? now : elapsed))
      case .turnComplete:
        geminiTurn = now; finalTurn = finishSent
        emit(captions.turnComplete(elapsedMS: now))
      default: return
      }
      if generation == epoch && engine == .gemini { scheduleSettle() }
    }
  }

  // Gemini may send both transcripts AFTER turnComplete. A natural pause can
  // commit a bilingual caption, but only a real post-end turn acknowledges Stop.
  private func scheduleSettle() {
    settleWork?.cancel()
    let epoch = generation
    let now = nowMS
    let deadline = geminiTurn.map { min($0 + 1500, now + 500) } ?? now + 2000
    settleWork = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: (max(deadline, now) - now) * 1_000_000) }
      catch { return }
      guard let self, self.generation == epoch, !Task.isCancelled, let captions = self.captions else { return }
      let settledAt = self.nowMS
      let forced = self.geminiTurn.map { settledAt >= $0 + 1500 } ?? false
      self.emit(forced ? captions.finish() : captions.settle(elapsedMS: settledAt))
      guard self.generation == epoch else { return }
      self.geminiTurn = nil
      if self.finalTurn { self.completeFinish(true) }
    }
  }

  func append(_ data: Data) {
    guard active && !finishRequested else { return }
    queue.append(data); flush()
  }
  // Capture stops at the caller. Only already queued audio may drain before finish.
  func finish(completion: @escaping (Bool) -> Void) {
    guard active && ready && !finishRequested else { completion(false); return }
    finishRequested = true; finishAt = Date(); finishCompletion = completion; flush()
  }
  private func completeFinish(_ confirmed: Bool) {
    let completion = finishCompletion; stop(); completion?(confirmed)
  }
  private func flush() {
    guard ready && active && !sending, let socket else { return }
    sending = true; let epoch = generation
    sendWork = Task { [weak self] in
      guard let self else { return }
      while self.active && self.generation == epoch, let data = self.queue.next() {
        self.sendAt = Date()
        do {
          for frame in self.framer.append(data, engine: self.engine) {
            guard self.generation == epoch && self.active else { return }
            try await socket.send(RealtimeProvider.audio(engine: self.engine, frame: frame))
          }
        } catch {
          if self.generation == epoch && self.active { self.fail((error as? RealtimeFailure) ?? .transport) }
          return
        }
        guard self.generation == epoch && self.active else { return }
        self.sendAt = nil; self.onMetric?(data.count)
      }
      if self.active && self.generation == epoch && self.finishRequested && !self.finishSent {
        self.sendAt = Date()
        do {
          if let frame = self.framer.finish(engine: self.engine) {
            try await socket.send(RealtimeProvider.audio(engine: self.engine, frame: frame))
          }
          guard self.generation == epoch && self.active else { return }
          self.finishSent = true
          try await socket.send(RealtimeProvider.finish(engine: self.engine))
        }
        catch { if self.generation == epoch && self.active { self.fail(.transport) }; return }
        guard self.generation == epoch && self.active else { return }
        self.sendAt = nil
      }
      if self.generation == epoch { self.sending = false }
    }
  }
  func stop() {
    settleWork?.cancel(); settleWork = nil
    captions = nil; geminiTurn = nil; finalTurn = false
    framer = RealtimeAudioFramer()
    aligner = LivePairAligner()
    finishRequested = false; finishSent = false; finishAt = nil; finishCompletion = nil
    generation += 1; active = false; ready = false; sending = false
    receiveWork?.cancel(); sendWork?.cancel(); healthWork?.cancel(); receiveWork = nil; sendWork = nil; healthWork = nil
    socket?.close(); socket = nil; queue.clear(); sendAt = nil; pingAt = nil
  }
  private func fail(_ failure: RealtimeFailure) { guard active else { return }; if finishRequested { completeFinish(false) } else { stop(); onFailure?(failure) } }
}
