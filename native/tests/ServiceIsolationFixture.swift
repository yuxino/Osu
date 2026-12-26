import UIKit
import Network

/// Drive the real selector, credential editor, receiver and client. Only the
/// broadcast sender uses TCP, over loopback. All provider sockets stay in memory.
@MainActor final class ServiceIsolationFixture {
  private typealias Object = [String: Any]
  private static let openService = "com.yuxino.osu.openai"
  private static let geminiService = "com.yuxino.osu.gemini"
  private static let openKey = "fixture-openai-only"
  private static let geminiKey = "fixture-gemini-only"
  private var keys = [ServiceIsolationFixture.openService: ServiceIsolationFixture.openKey]
  private var reads: [String] = []
  private var clients: [SubtitleEngine] = []
  private var sockets: [Socket] = []
  private var picks = 0
  private var stream: NWConnection?

  private final class Socket: RealtimeSocket {
    let token: String
    var sent: [Object] = []
    private var acknowledged = false
    private var pending: CheckedContinuation<Data, Error>?
    private(set) var closed = false
    init(_ token: String) { self.token = token }
    func send(_ text: String) async throws {
      guard !closed, !text.contains(token),
            let payload = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else {
        throw RealtimeFailure.invalidEvent
      }
      sent.append(payload)
    }
    func receive() async throws -> Data {
      guard !closed else { throw RealtimeFailure.transport }
      if !acknowledged, let setup = sent.first {
        acknowledged = true
        if let session = setup["session"] as? Object {
          return try JSONSerialization.data(withJSONObject: ["type": "session.updated", "session": session] as Object)
        }
        if setup["setup"] != nil { return Data(#"{"setupComplete":{}}"#.utf8) }
        throw RealtimeFailure.invalidConfiguration
      }
      return try await withCheckedThrowingContinuation { pending = $0 }
    }
    func rejectKey() {
      let waiter = pending; pending = nil
      waiter?.resume(returning: Data(#"{"error":{"code":403}}"#.utf8))
    }
    func close() {
      closed = true
      let waiter = pending; pending = nil
      waiter?.resume(throwing: RealtimeFailure.transport)
    }
    func ping() async throws {}
  }

  func controller() -> MimiPrototypeController {
    let defaults = UserDefaults.standard
    defaults.set(true, forKey: "osu.automaticLanguageDefaultsV1")
    defaults.set("alibaba", forKey: "mimi.engine")
    defaults.set("en", forKey: "mimi.openai.target")
    defaults.set("fr", forKey: "mimi.gemini.target")
    let store = CloudCredentials(isPresent: { [self] in keys[$0] != nil }, read: { [self] service in
      reads.append(service); return keys[service]
    }, save: { [self] value, service in keys[service] = value }, remove: { [self] in keys[$0] = nil })
    return MimiPrototypeController(cloudClient: { [self] engine in
      clients.append(engine)
      return RealtimeClient(engine: engine, factory: { [self] key in
        let socket = Socket(key); sockets.append(socket); return socket
      })
    }, credentials: store, requestBroadcast: { [self] in picks += 1; return true })
  }

  func run(_ controller: MimiPrototypeController, completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      defer { stream?.cancel(); sockets.forEach { $0.close() } }
      do {
        try await wait("inactive") { UIApplication.shared.applicationState == .active }
        let selector: UISegmentedControl = try find("home.engine", in: controller.view)
        let primary: UIButton = try find("home.primary", in: controller.view)
        try select(2, selector)
        try await start(primary, expectedPicks: 1)
        try await sendFrame(event: "started", byte: 3, count: 6400)
        try await verifyFrame(index: 0, engine: .openAI, byte: 3)
        guard !selector.isEnabled else { throw failure("selector_unlocked_during_capture") }

        // A transport failure permits a retry with the same provider only.
        sockets[0].close()
        try await wait("missing_openai_retry") { sockets.count == 2 && !sockets[1].sent.isEmpty }
        try await sendFrame(event: "heartbeat", byte: 5, count: 6400)
        try await verifyFrame(index: 1, engine: .openAI, byte: 5)
        try await rejectAndCheckStop(selector, primary, expectedIndex: 2)
        try select(3, selector)
        guard primary.configuration?.title == "添加 Gemini 密钥" else { throw failure("gemini_used_foreign_key") }
        primary.sendActions(for: .touchUpInside)
        try await wait("missing_gemini_editor") {
          guard let page = controller.presentedViewController else { return false }
          return page.viewIfLoaded?.window != nil && !page.isBeingPresented && page.transitionCoordinator == nil
        }
        guard let editor = (controller.presentedViewController as? UINavigationController)?.topViewController,
              editor.title == "Gemini 密钥", picks == 1, reads.count == 2, clients.count == 2 else {
          throw failure("unconfigured_gemini_started_service")
        }
        let input: UITextField = try find("credential.input", in: editor.view)
        let save: UIButton = try find("credential.save", in: editor.view)
        input.text = Self.geminiKey; input.sendActions(for: .editingChanged)
        guard save.isEnabled else { throw failure("gemini_save_unavailable") }
        save.sendActions(for: .touchUpInside)
        try await wait("gemini_save_timeout") { controller.presentedViewController == nil && primary.configuration?.title == "开始听" }
        try select(2, selector); try select(3, selector)
        try await start(primary, expectedPicks: 2)
        try await sendFrame(event: "started", byte: 7, count: 3200)
        try await verifyFrame(index: 2, engine: .gemini, byte: 7)
        try await rejectAndCheckStop(selector, primary, expectedIndex: 3)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        guard clients == [.openAI, .openAI, .gemini], reads == [Self.openService, Self.openService, Self.geminiService],
              sockets.map(\.token) == [Self.openKey, Self.openKey, Self.geminiKey],
              keys == [Self.openService: Self.openKey, Self.geminiService: Self.geminiKey],
              selector.selectedSegmentIndex == 3, picks == 2 else { throw failure("unexpected_provider_or_key") }
        completion(true, "openai_only_key_authenticated_pcm_same_service_retry_gemini_no_key_no_connection_separate_key_pcm_auth_error_no_fallback")
      } catch { completion(false, (error as NSError).domain) }
    }
  }

  private func verifyFrame(index: Int, engine: SubtitleEngine, byte: UInt8) async throws {
    try await wait("missing_audio_\(index)") { sockets.count == index + 1 && sockets[index].sent.count == 2 }
    let socket = sockets[index], setup = socket.sent[0], frame = socket.sent[1]
    let open = engine == .openAI
    guard clients.last == engine, reads.last == (open ? Self.openService : Self.geminiService),
          socket.token == (open ? Self.openKey : Self.geminiKey) else { throw failure("wrong_handshake_\(index)") }
    let encoded: String?
    if open {
      let audio = (setup["session"] as? Object)?["audio"] as? Object
      guard setup["type"] as? String == "session.update", (audio?["output"] as? Object)?["language"] as? String == "en",
            frame["type"] as? String == "session.input_audio_buffer.append" else { throw failure("wrong_openai_contract") }
      encoded = frame["audio"] as? String
    } else {
      let config = (setup["setup"] as? Object)?["generationConfig"] as? Object
      let audio = (frame["realtimeInput"] as? Object)?["audio"] as? Object
      guard (config?["translationConfig"] as? Object)?["targetLanguageCode"] as? String == "fr",
            audio?["mimeType"] as? String == "audio/pcm;rate=16000" else { throw failure("wrong_gemini_contract") }
      encoded = audio?["data"] as? String
    }
    guard let encoded, Data(base64Encoded: encoded) == Data(repeating: byte, count: open ? 9600 : 3200) else {
      throw failure("wrong_pcm_\(index)")
    }
  }
  private func rejectAndCheckStop(_ selector: UISegmentedControl, _ primary: UIButton, expectedIndex: Int) async throws {
    guard let socket = sockets.last else { throw failure("missing_socket") }
    socket.rejectKey()
    try await wait("auth_error_did_not_stop") { socket.closed && selector.isEnabled && primary.configuration?.title == "开始听" }
    stream?.cancel(); stream = nil
    guard selector.selectedSegmentIndex == expectedIndex,
          UserDefaults.standard.string(forKey: "mimi.engine") == (expectedIndex == 2 ? "openai" : "gemini") else {
      throw failure("auth_error_switched_provider")
    }
  }
  private func select(_ index: Int, _ selector: UISegmentedControl) throws {
    guard selector.isEnabled, selector.numberOfSegments == 4 else { throw failure("bad_selector") }
    selector.selectedSegmentIndex = index; selector.sendActions(for: .valueChanged)
  }
  private func start(_ primary: UIButton, expectedPicks: Int) async throws {
    try await wait("start_unavailable") { primary.isEnabled && primary.configuration?.title == "开始听" }
    let previous = reads.count
    primary.sendActions(for: .touchUpInside)
    try await wait("missing_broadcast_request") { picks == expectedPicks }
    guard reads.count == previous, clients.count == previous else { throw failure("connected_before_broadcast") }
    let connection = NWConnection(host: "127.0.0.1", port: 49371, using: .tcp)
    stream = connection; connection.start(queue: DispatchQueue(label: "osu.isolation.loopback"))
    try await wait("receiver_not_ready") { if case .ready = connection.state { return true }; return false }
  }
  private func sendFrame(event: String, byte: UInt8, count: Int) async throws {
    guard let stream else { throw failure("missing_loopback") }
    let audio = Data(repeating: byte, count: count).base64EncodedString()
    let data = try JSONSerialization.data(withJSONObject: ["key": MimiWire.key, "event": event, "audio": audio]) + Data([10])
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      stream.send(content: data, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      })
    }
  }
  private func find<T: UIView>(_ id: String, in view: UIView) throws -> T {
    func lookup(_ view: UIView) -> T? {
      if view.accessibilityIdentifier == id { return view as? T }
      for child in view.subviews { if let value = lookup(child) { return value } }
      return nil
    }
    guard let value = lookup(view) else { throw failure("missing_" + id) }
    return value
  }
  private func wait(_ step: String, until condition: () -> Bool) async throws {
    for _ in 0..<160 {
      if condition() { return }
      try await Task.sleep(nanoseconds: 25_000_000)
    }
    throw failure(step)
  }
  private func failure(_ reason: String) -> NSError { NSError(domain: reason, code: 1) }
}
