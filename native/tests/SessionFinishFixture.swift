import UIKit
import Network

// In-memory provider replies and authenticated loopback PCM drive the real UI,
// receiver and client. PiP is unavailable on this simulator, so termination is
// driven through the real 停止 button. No ReplayKit, Keychain or cloud service is used.
@MainActor final class SessionFinishFixture {
  private let picture = SubtitlePicture()
  private let tasks = FixtureBackgroundTasks()
  private weak var client: RealtimeClient?
  private var sockets: [FixtureRealtimeSocket] = []
  private var pickerRequests = 0
  private var connection: NWConnection?
  private var observer: NSObjectProtocol?
  private var captureClosed = false
  private var results: [String] = []

  func controller(systemBackground: Bool) -> MimiPrototypeController {
    tasks.useSystem = systemBackground
    UserDefaults.standard.set(true, forKey: "osu.automaticLanguageDefaultsV1")
    UserDefaults.standard.set("alibaba", forKey: "mimi.engine")
    UserDefaults.standard.set("auto", forKey: "mimi.alibaba.source")
    UserDefaults.standard.set("zh", forKey: "mimi.alibaba.target")
    return MimiPrototypeController(makeCloudClient: { [self] in
      let socket = FixtureRealtimeSocket(); socket.acknowledgeFinish = false; sockets.append(socket)
      let provider = RealtimeClient(factory: { _ in socket })
      client = provider
      return provider
    }, readCloudCredential: { "fixture-only" }, requestBroadcast: { [self] in pickerRequests += 1; return true }, picture: picture, backgroundTasks: tasks.provider)
  }

  func run(controller: MimiPrototypeController, completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      do {
        try await start(controller)
        let disconnected = sockets.last!
        disconnected.close()
        try await wait(timeout: 5) { self.sockets.count == 2 && self.sockets.last!.closed == false }
        guard !captureClosed, snapshot()["running"] as? Bool == true, button("停止", in: controller.view) != nil else { throw failure("cloud_disconnect_stopped_capture") }
        try await sendAudio(Data([4, 5, 6, 7]))
        try await wait { self.sockets.last!.sentAudio == 1 }
        guard !captureClosed, sockets.last!.sentFinish == 0 else { throw failure("cloud_reconnect_did_not_resume_audio") }
        try stopSession(controller); try await wait { self.sockets.last!.sentFinish == 1 }
        sockets.last!.confirmFinish(); try await stopped(controller)
        results.append("cloud_transport_reconnect_kept_capture")

        try await start(controller)
        let beforeCancel = sockets.count
        sockets.last!.close()
        try await waitForPendingRetry(controller, count: beforeCancel)
        try press("停止", in: controller.view); try await stopped(controller)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        guard sockets.count == beforeCancel else { throw failure("manual_stop_did_not_cancel_cloud_retry") }
        results.append("manual_stop_cancelled_cloud_retry")

        try await start(controller)
        let beforeEOF = sockets.count
        sockets.last!.close()
        try await waitForPendingRetry(controller, count: beforeEOF)
        guard let stream = connection else { throw failure("missing_capture_connection") }
        stream.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        try await stopped(controller)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        guard sockets.count == beforeEOF else { throw failure("broadcast_end_did_not_cancel_cloud_retry") }
        results.append("broadcast_end_cancelled_cloud_retry")

        try await start(controller)
        for retry in 1...3 {
          let count = sockets.count
          sockets.last!.close()
          try await wait(timeout: 6) { self.sockets.count == count + 1 }
          guard !captureClosed, snapshot()["running"] as? Bool == true else { throw failure("cloud_retry_\(retry)_stopped_capture") }
        }
        sockets.last!.close()
        try await stopped(controller)
        guard labels(in: controller.view).contains(where: { $0.contains("翻译连接未能恢复") }) else { throw failure("cloud_retry_exhaustion_not_explained") }
        results.append("cloud_retry_exhaustion_stopped_capture")

        try await start(controller)
        try stopSession(controller)
        // A transport close during finishing must leave the finalization intact.
        connection?.cancel()
        guard tasks.hasFinish, !sockets.last!.closed else { throw failure("duplicate_stop_cancelled_finish") }
        try await wait { self.sockets.last!.sentFinish == 1 }
        sockets.last!.confirmFinish()
        try await stopped(controller)
        guard picture.translated == "这是最后一句。" else { throw failure("last_translation_lost") }
        results.append("confirmed_tail_and_duplicate_stop")

        try await start(controller); try stopSession(controller)
        try await stopped(controller, timeout: 11)
        guard labels(in: controller.view).contains(where: { $0.contains("部分末句") }) else { throw failure("timeout_not_explained") }
        results.append("server_timeout")

        try await start(controller); try stopSession(controller)
        guard let expired = tasks.finishExpiration else { throw failure("missing_expiration") }
        expired(); try await stopped(controller)
        results.append("system_expiration")

        try await start(controller); tasks.denyFinish = true
        // The finish task is intentionally denied here, so skip the bounded-
        // finish assertions and require only the immediate full stop.
        try press("停止", in: controller.view); try await stopped(controller)
        guard sockets.last!.sentFinish == 0 else { throw failure("denied_task_kept_network_work") }
        tasks.denyFinish = false; results.append("background_task_denied")

        try await start(controller); try stopSession(controller)
        guard let oldExpiration = tasks.finishExpiration else { throw failure("missing_cancel_expiration") }
        try press("立即结束", in: controller.view); try await stopped(controller)
        try await start(controller)
        oldExpiration()
        guard snapshot()["running"] as? Bool == true, !sockets.last!.closed else { throw failure("old_expiration_stopped_new_session") }
        try stopSession(controller); try await wait { self.sockets.last!.sentFinish == 1 }
        sockets.last!.confirmFinish(); try await stopped(controller)
        results.append("cancel_restart_ignores_old_expiration")
        try await verifyQuietReconnect(controller)
        try await verifySessionUX(controller)
        try await verifyUnnumberedReconnect(controller)
        completion(true, results.joined(separator: ","))
      } catch { connection?.cancel(); completion(false, (error as NSError).domain) }
    }
  }

  // The runner opens Settings after the ready marker, so this path really runs
  // while UIApplication is backgrounded. It uses actual UIKit background tasks.
  func runInBackground(controller: MimiPrototypeController, acknowledge: Bool, completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      do {
        try await start(controller)
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            if let observer = self.observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
            do {
              try await Task.sleep(nanoseconds: 500_000_000)
              guard UIApplication.shared.applicationState == .background else { throw self.failure("not_backgrounded") }
              self.tasks.onFinishEnd = { [weak self] in
                guard let self else { return }
                let valid = UIApplication.shared.applicationState == .background && self.isStopped(controller) && self.tasks.releaseWasClean && (!acknowledge || self.picture.translated == "这是最后一句。")
                // Record before ending the final UIKit assertion; the app may
                // suspend immediately afterward, which is the behavior under test.
                completion(valid, acknowledge ? "background_tail_confirmed_then_released" : "background_timeout_closed_then_released")
              }
              try self.stopSession(controller)
              if acknowledge {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                self.sockets.last!.confirmFinish()
              }
            } catch { completion(false, (error as NSError).domain) }
          }
        }
        let marker = DiagnosticStore.shared.directory.deletingLastPathComponent().appendingPathComponent("background-finish-ready.json")
        try Data("{\"ready\":true}".utf8).write(to: marker, options: .atomic)
      } catch { completion(false, (error as NSError).domain) }
    }
  }

  private func start(_ controller: MimiPrototypeController, eventOnly: Bool = false) async throws {
    try await wait { UIApplication.shared.applicationState == .active && self.button("开始听", in: controller.view) != nil }
    let count = sockets.count
    let requests = pickerRequests
    try press("开始听", in: controller.view)
    try await wait { self.pickerRequests == requests + 1 }
    captureClosed = false
    let stream = NWConnection(host: "127.0.0.1", port: 49371, using: .tcp); connection = stream
    stream.start(queue: DispatchQueue(label: "osu.finish.fixture"))
    try await wait { if case .ready = stream.state { return true }; return false }
    stream.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, ended, error in
      Task { @MainActor in
        guard let self, self.connection === stream else { return }
        if ended || error != nil { self.captureClosed = true }
      }
    }
    var fields = ["key": MimiWire.key, "event": "started"]
    if !eventOnly { fields["audio"] = Data([0, 1, 2, 3]).base64EncodedString() }
    let packet = try JSONSerialization.data(withJSONObject: fields) + Data([10])
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      stream.send(content: packet, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      })
    }
    try await wait { self.sockets.count == count + 1 && self.sockets.last!.sentAudio == (eventOnly ? 0 : 1) && controller.presentedViewController == nil && self.snapshot()["running"] as? Bool == true }
  }
  private func waitForPendingRetry(_ controller: MimiPrototypeController, count: Int) async throws {
    // Stop is already enabled before the socket failure reaches the controller.
    // Wait for the first backoff on the main actor, before any replacement socket.
    try await wait {
      self.labels(in: controller.view).contains(L10n.text("reconnecting", 1)) &&
        self.button("停止", in: controller.view) != nil
    }
    guard sockets.count == count, !captureClosed else { throw failure("missed_pending_cloud_retry") }
  }
  private func stopSession(_ controller: MimiPrototypeController) throws {
    try press("停止", in: controller.view)
    let state = snapshot()
    guard tasks.hasFinish, state["captureState"] as? String == "finishing", state["running"] as? Bool == false, state["pip"] as? Bool == false, !sockets.last!.closed else { throw failure("stop_not_bounded_or_snapshot_still_capturing state=\(state) hasFinish=\(tasks.hasFinish) closed=\(sockets.last?.closed ?? true) count=\(sockets.count)") }
  }
  private func sendAudio(_ audio: Data?, event: String = "heartbeat") async throws {
    guard let connection else { throw failure("missing_capture_connection") }
    var fields = ["key": MimiWire.key, "event": event]
    fields["audio"] = audio?.base64EncodedString()
    let packet = try JSONSerialization.data(withJSONObject: fields) + Data([10])
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connection.send(content: packet, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      })
    }
  }
  private func stopped(_ controller: MimiPrototypeController, timeout: Double = 3) async throws {
    try await wait(timeout: timeout) { self.isStopped(controller) && self.captureClosed }
    guard tasks.activeCount == 0, tasks.releaseWasClean else { throw failure("background_task_released_before_cleanup_or_leaked") }
    connection?.cancel(); connection = nil
  }
  private func isStopped(_ controller: MimiPrototypeController) -> Bool {
    let state = snapshot()
    return state["running"] as? Bool == false && state["pip"] as? Bool == false && state["captureState"] as? String == "stopped" && sockets.last?.closed == true && button("开始听", in: controller.view) != nil
  }
  private func snapshot() -> [String: Any] { FixtureBackgroundTasks.snapshot() }
  private func wait(timeout: Double = 3, line: Int = #line, until condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
    guard condition() else { throw failure("state_transition_timeout_line_\(line)") }
  }
  private func button(_ title: String, in view: UIView) -> UIButton? {
    if let button = view as? UIButton, button.configuration?.title == title, button.isEnabled { return button }
    return view.subviews.lazy.compactMap { self.button(title, in: $0) }.first
  }
  private func press(_ title: String, in view: UIView) throws {
    guard let button = button(title, in: view) else { throw failure("action_unavailable") }
    button.sendActions(for: .touchUpInside)
  }
  private func labels(in view: UIView) -> [String] { (view as? UILabel).flatMap { $0.text }.map { [$0] } ?? view.subviews.flatMap { labels(in: $0) } }
  private func failure(_ name: String) -> NSError { NSError(domain: name, code: 1) }
}

@MainActor private final class FixtureBackgroundTasks {
  var useSystem = false, denyFinish = false
  var onFinishEnd: (() -> Void)?
  private var sequence = 0
  private var active: [UIBackgroundTaskIdentifier: (name: String, expiration: BackgroundTaskProvider.ExpirationHandler)] = [:]
  private(set) var releaseWasClean = true
  var activeCount: Int { active.count }
  var hasFinish: Bool { finishExpiration != nil }
  var finishExpiration: BackgroundTaskProvider.ExpirationHandler? { active.values.first { $0.name == "Finish Osu subtitles" }?.expiration }
  var provider: BackgroundTaskProvider {
    BackgroundTaskProvider(begin: { [unowned self] name, expiration in
      if name == "Finish Osu subtitles" && denyFinish { return .invalid }
      sequence += 1
      let identifier = useSystem ? BackgroundTaskProvider.application.begin(name, expiration) : UIBackgroundTaskIdentifier(rawValue: sequence)
      if identifier != .invalid { active[identifier] = (name, expiration) }
      return identifier
    }, end: { [unowned self] identifier in
      guard let task = active.removeValue(forKey: identifier) else { releaseWasClean = false; return }
      if task.name == "Finish Osu subtitles" {
        let state = Self.snapshot()
        releaseWasClean = releaseWasClean && state["running"] as? Bool == false && state["pip"] as? Bool == false && state["captureState"] as? String == "stopped"
        onFinishEnd?()
      }
      if useSystem { BackgroundTaskProvider.application.end(identifier) }
    })
  }
  static func snapshot() -> [String: Any] {
    let file = DiagnosticStore.shared.directory.deletingLastPathComponent().appendingPathComponent("probe-status.json")
    guard let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
  }
}

private extension FixtureBackgroundTasks {
  var handoff: (id: UIBackgroundTaskIdentifier, expire: BackgroundTaskProvider.ExpirationHandler)? {
    guard let entry = active.first(where: { $0.value.name == "Connect Osu Audio" }) else { return nil }
    return (entry.key, entry.value.expiration)
  }
}

private extension SessionFinishFixture {
  func verifyQuietReconnect(_ controller: MimiPrototypeController) async throws {
    var issues: [String] = []
    for paused in [false,true] {
      try await start(controller)
      try await wait { self.picture.translated == "你好" }
      let count = sockets.count
      sockets.last!.close()
      // A paused capture should stay paused when the new client connects.
      if paused { try await sendAudio(nil, event: "paused") }
      try await wait(timeout: 5) { self.sockets.count == count + 1 }
      let new = sockets.last!
      new.streamingLyrics = true
      new.acknowledgeFinish = true
      // Let the fake session.updated reach onReady, even when paused and
      // there is no new packet to wait for.
      try await Task.sleep(nanoseconds: 200_000_000)
      if !paused { try await sendAudio(Data(repeating: 0, count: 3200)) }
      let state: CaptureReadiness.State = paused ? .paused : .silent
      try await wait(timeout: 6) { self.snapshot()["captureState"] as? String == state.rawValue }
      if !labels(in: controller.view).contains(where: { $0.contains(state.message) }) {
        issues.append("wrong_status_" + state.rawValue)
      }
      try press("停止", in: controller.view)
      try await stopped(controller)
      if picture.translated != "你好" || picture.preview.accessibilityValue?.contains("你好") != true ||
         picture.preview.accessibilityValue?.contains("等待") == true {
        issues.append("lost_caption_" + state.rawValue)
      }
      if new.sentFinish != 1 || new.sentAudio != (paused ? 0 : 1) { issues.append("unexpected_\(state.rawValue)_finish_\(new.sentFinish)_audio_\(new.sentAudio)") }
    }
    try await start(controller, eventOnly: true)
    sockets.last!.acknowledgeFinish = true
    try await Task.sleep(nanoseconds: 200_000_000)
    // The broadcast extension ends the stream with EOF, not a JSON event.
    connection?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    try await stopped(controller)
    guard sockets.last?.sentFinish == 1 else { throw failure("eof_did_not_finish") }
    if labels(in: controller.view).contains(where: { $0.contains("最后的字幕留在这里") }) ||
        picture.preview.accessibilityValue?.contains("等待") == true {
      issues.append("empty_broadcast_claimed_caption")
    }
    guard issues.isEmpty else { throw failure(issues.joined(separator: ",")) }
    results.append("reconnect_silent_paused_preserves_caption_broadcast_end_without_tail")
  }

  private func verifyUnnumberedReconnect(_ controller: MimiPrototypeController) async throws {
    let previous = picture.showsOriginal
    defer { picture.showsOriginal = previous }
    picture.showsOriginal = true
    var problems: [String] = []
    for mode in ["source", "translation", "mixed", "both"] {
      try await start(controller, eventOnly: true)
      guard let old = client else { throw failure("no_initial_client") }
      let oldSource = old.onSource, oldTranslation = old.onTranslation
      let first = sockets.last!
      try await wait { first.setupAcknowledged }
      first.sendUnnumbered(source: "A", translation: "甲")
      try await wait { self.picture.preview.accessibilityValue == "A\n甲" }
      let count = sockets.count
      first.close()
      try await wait(timeout: 5) { self.sockets.count == count + 1 }
      let next = sockets.last!
      try await wait { next.setupAcknowledged }
      next.acknowledgeFinish = true
      if picture.preview.accessibilityValue != "A\n甲" { problems.append("lost_on_reconnect") }
      if mode == "mixed" { next.sendNumberedSource("C") }
      if mode == "source" || mode == "both" {
        next.sendUnnumbered(source: "B")
        try await wait { self.picture.original == "B" }
        if picture.preview.accessibilityValue != "甲" { problems.append("wrong_source_" + mode) }
      }
      if mode != "source" {
        next.sendUnnumbered(translation: "乙")
        try await wait { self.picture.translated == "乙" }
      }
      if mode == "both" {
        if picture.preview.accessibilityValue != "B\n乙" { problems.append("pair_missing") }
        next.sendUnnumbered(source: "D", translation: "丁")
        try await wait { self.picture.preview.accessibilityValue == "D\n丁" }
      }
      withExtendedLifetime(old) {
        oldSource?("旧原文", "", true)
        oldTranslation?("旧译文", "", true)
      }
      try press("停止", in: controller.view)
      try await stopped(controller)
      let expected = mode == "source" ? "甲" : (mode == "both" ? "D\n丁" : "乙")
      if picture.preview.accessibilityValue != expected { problems.append("wrong_stop_" + mode) }
    }
    guard problems.isEmpty else { throw failure(problems.joined(separator: ",")) }
    results.append("unnumbered_pairs_bound_to_connection")
  }

  func verifySessionUX(_ controller: MimiPrototypeController) async throws {
    func visible(_ id: String, in view: UIView) -> UIView? {
      guard !view.isHidden, view.alpha > 0 else { return nil }
      if view.accessibilityIdentifier == id { return view }
      for child in view.subviews {
        if let match = visible(id, in: child) { return match }
      }
      return nil
    }
    func tap(_ id: String) throws {
      guard let b = visible(id, in: controller.view) as? UIButton, b.isEnabled else { throw failure("unavailable_\(id)") }
      b.sendActions(for: .touchUpInside)
    }
    var issues: [String] = []
    for silent in [false, true] {
      try await start(controller, eventOnly: true)
      guard let socket = sockets.last, socket.sentAudio == 0 else { throw failure("unexpected_initial_pcm") }
      // With streamingLyrics, only every tenth packet produces a caption.
      // Acknowledge without confirmFinish(), which injects a nonempty last line.
      socket.streamingLyrics = true
      socket.acknowledgeFinish = true
      if silent {
        try await sendAudio(Data(repeating: 0, count: 3200))
        try await wait { self.snapshot()["captureState"] as? String == "silent" }
      }
      let expected: CaptureReadiness.State = silent ? .silent : .waitingForAudio
      try await wait { self.snapshot()["captureState"] as? String == expected.rawValue }
      let phase = visible("home.phase", in: controller.view) as? UILabel
      let hint = visible("home.serviceHint", in: controller.view) as? UILabel
      guard phase?.text == (silent ? "收到静音" : "等待声音"),
            hint?.text?.contains("关闭小窗不会停止收音") == true,
            hint?.text?.contains("按用量计费") == true else { throw failure("capture_feedback_missing") }
      picture.onStatus?("pipOpened")
      let status = (visible("home.status", in: controller.view) as? UILabel)?.text ?? ""
      if !status.contains(expected.message) { issues.append("pip_overwrote_\(expected.rawValue)") }
      try tap("home.primary")
      try await stopped(controller)
      guard let metrics = snapshot()["metrics"] as? [String: NSNumber],
            metrics["audioFrames"]?.intValue == (silent ? 1 : 0),
            metrics["recognitionUpdates"]?.intValue == 0,
            metrics["translationUpdates"]?.intValue == 0 else { throw failure("incorrect_no_caption_input") }
      if picture.translated.contains("等待") || picture.original.contains("等待") {
        issues.append("stale_preview_after_\(expected.rawValue)")
      }
    }

    let before = sockets.count, requests = pickerRequests
    try tap("home.primary")
    try await wait { self.pickerRequests == requests + 1 }
    guard let previous = tasks.handoff else { throw failure("missing_first_handoff") }
    // The fake picker returns immediately. A second explicit tap must survive
    // the one-second debounce even when the system panel was dismissed quickly.
    try tap("home.primary")
    do { try await wait { self.pickerRequests == requests + 2 } }
    catch { issues.append("quick_retry_lost") }
    try tap("home.secondary")
    guard tasks.activeCount == 0, snapshot()["running"] as? Bool == false,
          sockets.count == before else { throw failure("cancel_left_capture_active") }
    let afterCancel = pickerRequests
    try tap("home.primary")
    try await wait { self.pickerRequests == afterCancel + 1 }
    guard let current = tasks.handoff, previous.id != current.id else { throw failure("missing_new_handoff") }
    previous.expire()
    if tasks.handoff?.id != current.id || snapshot()["running"] as? Bool != true {
      issues.append("old_handoff_expired_new_session")
    }
    current.expire()
    guard tasks.activeCount == 0, tasks.releaseWasClean, sockets.count == before,
          snapshot()["running"] as? Bool == false else { throw failure("handoff_expired_while_waiting") }
    guard issues.isEmpty else { throw failure(issues.joined(separator: ",")) }
    results.append("no_pcm_silent_pcm_pip_status_stop_picker_retry_cancel_stale_handoff")
  }
}
