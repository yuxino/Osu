import UIKit

// Older lifecycle fixtures model the Alibaba wire contract only. Keep their
// adapters here, never in production or behind a simulator check in the app.
extension MimiPrototypeController {
  convenience init(makeCloudClient: @escaping () -> RealtimeClient, readCloudCredential: @escaping () throws -> String?,
                   saveCloudCredential: ((String) throws -> Void)? = nil, removeCloudCredential: (() throws -> Void)? = nil,
                   requestBroadcast: (() -> Bool)? = nil, picture: SubtitlePicture = SubtitlePicture(),
                   backgroundTasks: BackgroundTaskProvider? = nil) {
    let service = SubtitleEngine.alibaba.credentialService
    let credentials = CloudCredentials(isPresent: { id in
      guard id == service else { return false }
      return try readCloudCredential() != nil
    }, read: { id in id == service ? try readCloudCredential() : nil }, save: { value, id in
      guard id == service, let saveCloudCredential else { throw CloudCredentialStore.Failure.unavailable }
      try saveCloudCredential(value)
    }, remove: { id in
      guard id == service, let removeCloudCredential else { throw CloudCredentialStore.Failure.unavailable }
      try removeCloudCredential()
    })
    self.init(cloudClient: { _ in makeCloudClient() }, credentials: credentials, requestBroadcast: requestBroadcast,
              picture: picture, backgroundTasks: backgroundTasks)
  }
}

/// Exercises real UIKit actions with disposable in-memory keys, never Keychain.
@MainActor final class InteractionFixture {
  private var keys: [String: String] = [:]
  private var key: String? { keys["com.yuxino.osu.alibaba"] }
  private var lookups: [String] = []
  private var keyReads = 0
  private var failNextRemoval = true
  private var failNextSave = true
  private var saves = 0
  private var broadcasts = 0
  private var cloudClients = 0
  func controller() -> MimiPrototypeController {
    UserDefaults.standard.set(true, forKey: "osu.automaticLanguageDefaultsV1")
    UserDefaults.standard.set("alibaba", forKey: "mimi.engine")
    UserDefaults.standard.set("auto", forKey: "mimi.alibaba.source")
    UserDefaults.standard.set("zh", forKey: "mimi.alibaba.target")
    UserDefaults.standard.set(false, forKey: "osu.showOriginalSubtitles")
    UserDefaults.standard.removeObject(forKey: CaptionSize.preference)
    UserDefaults.standard.set("ja", forKey: "mimi.openai.source")
    UserDefaults.standard.set("en", forKey: "mimi.openai.target")
    UserDefaults.standard.set("zh_tw", forKey: "mimi.gemini.target")
    let credentials = CloudCredentials(isPresent: { [self] service in
      lookups.append(service); return keys[service] != nil
    }, read: { [self] service in
      keyReads += 1; return keys[service]
    }, save: { [self] value, service in
      saves += 1
      if failNextSave { failNextSave = false; throw CloudCredentialStore.Failure.unavailable }
      keys[service] = value
    }, remove: { [self] service in
      if failNextRemoval { failNextRemoval = false; throw CloudCredentialStore.Failure.unavailable }
      keys.removeValue(forKey: service)
    })
    return MimiPrototypeController(cloudClient: { [self] engine in
      cloudClients += 1
      return RealtimeClient(engine: engine, factory: { _ in FixtureRealtimeSocket() })
    }, credentials: credentials, requestBroadcast: { [self] in broadcasts += 1; return true })
  }
  func showExample(in controller: MimiPrototypeController) throws {
    let play: UIButton = try find("home.example", in: controller.view)
    let original: UIButton = try find("home.original", in: controller.view)
    play.sendActions(for: .touchUpInside)
    original.sendActions(for: .touchUpInside)
  }
  func run(_ controller: MimiPrototypeController, completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      do {
        try await wait { UIApplication.shared.applicationState == .active }
        controller.view.layoutIfNeeded()
        let primary: UIButton = try find("home.primary", in: controller.view)
        let local: UIButton = try find("home.local", in: controller.view)
        guard !local.isHidden, local.isEnabled, local.bounds.height >= 44,
              controller.view.safeAreaLayoutGuide.layoutFrame.contains(local.convert(local.bounds, to: controller.view)) else { throw fail("local_action_unreachable") }
        let settings: UIButton = try find("home.settings", in: controller.view)
        let frame = primary.convert(primary.bounds, to: controller.view)
        guard controller.view.safeAreaLayoutGuide.layoutFrame.contains(frame), frame.height >= 48 else { throw fail("primary_outside_safe_area") }
        let scroll: UIScrollView = try find("home.scroll", in: controller.view)
        let order = controller.view.accessibilityElements as? [UIView]
        guard let order, order.count == 3, settings.isDescendant(of: order[0]),
              order[1] === scroll, primary.isDescendant(of: order[2]) else { throw fail("reading_order") }
        let settingsPoint = settings.convert(CGPoint(x: settings.bounds.midX, y: settings.bounds.midY), to: controller.view)
        guard controller.view.hitTest(settingsPoint, with: nil) === settings else { throw fail("settings_hit_test") }
        scroll.contentOffset = CGPoint(x: 0, y: max(100, scroll.contentSize.height - scroll.bounds.height))
        controller.view.layoutIfNeeded()
        guard primary.convert(primary.bounds, to: controller.view) == frame, controller.view.safeAreaLayoutGuide.layoutFrame.contains(settings.convert(settings.bounds, to: controller.view)) else { throw fail("actions_scroll_away") }
        scroll.contentOffset = .zero

        let service: UISegmentedControl = try find("home.engine", in: controller.view)
        let sizes: UISegmentedControl = try find("home.captionSize", in: controller.view)
        let demo: UIView = try find("example.captions", in: controller.view)
        let live: UIView = try find("live.captions", in: controller.view)
        let settingsIcon = settings.imageView
        guard settings.bounds.width >= 44, settings.bounds.height >= 44, let icon = settingsIcon,
              abs(icon.center.x - settings.bounds.midX) < 2,
              settings.bounds.contains(icon.frame) else { throw fail("settings_icon_or_hit_target_clipped") }
        scroll.scrollRectToVisible(service.convert(service.bounds, to: scroll).insetBy(dx: 0, dy: -4), animated: false)
        controller.view.layoutIfNeeded()
        let visibleService = service.convert(service.bounds, to: controller.view)
        let viewport = scroll.convert(scroll.bounds, to: controller.view)
        guard viewport.insetBy(dx: -1, dy: -1).contains(visibleService), visibleService.maxY < frame.minY,
              service.accessibilityLabel == "翻译服务",
              (0..<4).allSatisfy({ service.titleForSegment(at: $0)?.isEmpty == false }) else { throw fail("service_obscured_or_unlabeled") }
        for id in ["home.source", "home.target"] {
          let item: UIButton = try find(id, in: controller.view)
          scroll.scrollRectToVisible(item.convert(item.bounds, to: scroll), animated: false)
          controller.view.layoutIfNeeded()
          let rect = item.convert(item.bounds, to: controller.view)
          let hit = controller.view.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil)
          guard viewport.insetBy(dx: -1, dy: -1).contains(rect), rect.maxY <= frame.minY, hit === item,
                item.configuration?.title?.isEmpty == false else { throw fail("language_obscured_" + id) }
        }
        scroll.contentOffset = .zero
        let previous = live.accessibilityValue
        guard sizes.selectedSegmentIndex == CaptionSize.standard.rawValue, service.numberOfSegments == 4, service.selectedSegmentIndex == 0 else { throw fail("wrong_defaults") }
        try showExample(in: controller)
        let demoHint: UILabel = try find("home.serviceHint", in: controller.view)
        guard primary.isHidden, local.isHidden, demoHint.text?.contains("不计费") == true else { throw fail("demo_shows_cloud_action") }
        guard live.isHidden, !demo.isHidden, demo.accessibilityValue == "次は、海の見える駅です。\n下一站，能看见海。" else { throw fail("wrong_example") }
        controller.view.layoutIfNeeded()
        for id in ["home.example", "home.original"] {
          let action: UIButton = try find(id, in: controller.view)
          guard let label = action.titleLabel, action.bounds.height >= 44,
                label.bounds.width + 1 >= label.intrinsicContentSize.width,
                label.bounds.height <= ceil(label.font.lineHeight) + 1 else { throw fail("wrapped_or_clipped_\(id)") }
        }
        sizes.selectedSegmentIndex = CaptionSize.large.rawValue
        sizes.sendActions(for: .valueChanged)
        guard CaptionSize.saved(in: .standard) == .large else { throw fail("size_not_saved") }
        try await wait { demo.accessibilityValue?.contains("请看右边的车窗。") == true }
        let pause: UIButton = try find("home.example.pause", in: controller.view)
        let next: UIButton = try find("home.example.next", in: controller.view)
        let previousLine: UIButton = try find("home.example.previous", in: controller.view)
        guard pause.isEnabled && next.isEnabled && previousLine.isEnabled else { throw fail("missing_example_controls") }
        pause.sendActions(for: .touchUpInside)
        guard pause.accessibilityLabel == "继续示例" else { throw fail("pause_not_effective") }
        next.sendActions(for: .touchUpInside)
        guard demo.accessibilityValue?.contains("看见那座白色灯塔了吗？") == true else { throw fail("wrong_next_example") }
        previousLine.sendActions(for: .touchUpInside)
        guard demo.accessibilityValue?.contains("请看右边的车窗。") == true else { throw fail("wrong_previous_example") }
        pause.sendActions(for: .touchUpInside)
        guard pause.accessibilityLabel == "暂停示例" else { throw fail("resume_not_effective") }
        guard broadcasts == 0, cloudClients == 0, saves == 0 else { throw fail("example_used_live_service") }
        try press("结束示例", in: controller.view)
        guard !primary.isHidden, !local.isHidden, demoHint.text?.contains("Apple 本地不上传") == true,
              demoHint.text?.contains("云端收音后上传至") == true, demoHint.text?.contains("按用量计费") == true else { throw fail("cloud_action_not_restored") }
        guard demo.isHidden, !live.isHidden, live.accessibilityValue?.contains(previous ?? "missing") == true else { throw fail("live_preview_replaced") }
        let original: UIButton = try find("home.original", in: controller.view)
        original.sendActions(for: .touchUpInside)
        let beforeLocal = lookups.count
        local.sendActions(for: .touchUpInside)
        guard local.isHidden, service.selectedSegmentIndex == 1, controller.presentedViewController == nil,
              UserDefaults.standard.string(forKey: "mimi.engine") == "apple", beforeLocal == lookups.count else { throw fail("local_not_selected") }
        service.selectedSegmentIndex = 0; service.sendActions(for: .valueChanged)
        guard UserDefaults.standard.string(forKey: "mimi.engine") == "alibaba", broadcasts == 0, cloudClients == 0 else { throw fail("engine_side_effect") }
        try press("播放示例", in: controller.view)
        primary.sendActions(for: .touchUpInside)
        try await wait { controller.presentedViewController is UINavigationController }
        guard demo.isHidden, !live.isHidden else { throw fail("example_over_key_entry") }
        let editor = (controller.presentedViewController as! UINavigationController).topViewController!
        let input: UITextField = try find("credential.input", in: editor.view)
        let save: UIButton = try find("credential.save", in: editor.view)
        guard !save.isEnabled else { throw fail("empty_key_save_enabled") }
        input.text = "bad"; input.sendActions(for: .editingChanged)
        guard !save.isEnabled else { throw fail("invalid_key_save_enabled") }
        input.text = " fixture-only-key "; input.sendActions(for: .editingChanged)
        guard save.isEnabled else { throw fail("valid_key_save_disabled") }
        save.sendActions(for: .touchUpInside)
        let feedback: UILabel = try find("credential.feedback", in: editor.view)
        guard key == nil, input.text == " fixture-only-key ", !feedback.isHidden, feedback.text?.contains("输入已保留") == true else { throw fail("failed_save_lost_input_or_feedback") }
        save.sendActions(for: .touchUpInside)
        try await wait { controller.presentedViewController == nil }
        guard local.isHidden, key == "fixture-only-key", saves == 2, input.text == "", primary.configuration?.title == "开始听" else { throw fail("save_retry_did_not_update_home") }

        original.sendActions(for: .touchUpInside)
        settings.sendActions(for: .touchUpInside)
        try await wait { controller.presentedViewController != nil }
        let page = controller.presentedViewController!
        let toggle = descendants(page.view).compactMap { $0 as? UISwitch }.first!
        guard toggle.isOn, UserDefaults.standard.bool(forKey: "osu.showOriginalSubtitles") else { throw fail("home_original_not_synced") }
        toggle.isOn = false; toggle.sendActions(for: .valueChanged)
        guard original.accessibilityValue == "已关闭", !UserDefaults.standard.bool(forKey: "osu.showOriginalSubtitles") else { throw fail("settings_original_not_synced") }
        try press("阿里云密钥", in: page.view)
        try await wait { page.presentedViewController is UINavigationController }
        let replacement = (page.presentedViewController as! UINavigationController).topViewController!
        let replacementInput: UITextField = try find("credential.input", in: replacement.view)
        replacementInput.text = "discarded-fixture-key"; replacementInput.sendActions(for: .editingChanged)
        let cancel = replacement.navigationItem.leftBarButtonItem!
        UIApplication.shared.sendAction(cancel.action!, to: cancel.target, from: cancel, for: nil)
        try await wait { page.presentedViewController == nil }
        guard key == "fixture-only-key", replacementInput.text == "" else { throw fail("cancel_changed_saved_key") }
        try press("阿里云密钥", in: page.view)
        try await wait { page.presentedViewController is UINavigationController }
        let removal = (page.presentedViewController as! UINavigationController).topViewController!
        try press("移除已保存密钥", in: removal.view)
        let keep: UIButton = try find("credential.keep", in: removal.view)
        guard key != nil, keep.superview?.isHidden == false else { throw fail("removal_without_confirmation") }
        keep.sendActions(for: .touchUpInside)
        guard key != nil, keep.superview?.isHidden == true else { throw fail("removal_cancel_lost_key") }
        try press("移除已保存密钥", in: removal.view)
        try press("确认移除", in: removal.view)
        let error: UILabel = try find("credential.removalFeedback", in: removal.view)
        guard !error.isHidden, key != nil, error.text?.contains("未能移除") == true else { throw fail("removal_error_lost_key") }
        try press("保留密钥", in: removal.view)
        let back = removal.navigationItem.leftBarButtonItem!
        UIApplication.shared.sendAction(back.action!, to: back.target, from: back, for: nil)
        try await wait { page.presentedViewController == nil }
        try press("完成", in: page.view)
        try await wait { controller.presentedViewController == nil }
        try await verifyCloudSelection(controller, service: service, primary: primary, settings: settings)
        completion(true, "offline_example_pause_next_previous_size_pinned_actions_four_engines_upload_fee_model_languages_isolated_keys_invalid_save_retry_cancel_original_sync_remove_cancel_failure_retry")
      } catch { completion(false, (error as NSError).domain) }
    }
  }
  private func verifyCloudSelection(_ controller: MimiPrototypeController, service: UISegmentedControl,
                                    primary: UIButton, settings: UIButton) async throws {
    let source: UIButton = try find("home.source", in: controller.view)
    let target: UIButton = try find("home.target", in: controller.view)
    let hint: UILabel = try find("home.serviceHint", in: controller.view)
    for (index, engine, recipient, expected) in [(2, SubtitleEngine.openAI, "OpenAI", LanguageSelection.display("en")),
                                                (3, .gemini, "Google Gemini", "繁体中文")] {
      service.selectedSegmentIndex = index; service.sendActions(for: .valueChanged)
      guard UserDefaults.standard.string(forKey: "mimi.engine") == engine.rawValue,
            source.configuration?.title == "自动识别", !source.isEnabled, target.isEnabled,
            target.configuration?.title == expected, hint.text?.contains(recipient) == true,
            hint.text?.contains("计费") == true, primary.configuration?.title == "添加 \(engine.credentialTitle)",
            lookups.last == "com.yuxino.osu.\(engine.rawValue)" else { throw fail("wrong_home_\(engine.rawValue)") }
      primary.sendActions(for: .touchUpInside)
      try await wait { controller.presentedViewController is UINavigationController }
      let editor = (controller.presentedViewController as! UINavigationController).topViewController!
      let input: UITextField = try find("credential.input", in: editor.view)
      let model: UILabel = try find("credential.model", in: editor.view)
      let destination: UILabel = try find("credential.destination", in: editor.view)
      guard editor.title == engine.credentialTitle, model.text == engine.model,
            destination.text?.contains(recipient) == true, destination.text?.contains("计费") == true,
            input.isSecureTextEntry, (input.text ?? "").isEmpty else { throw fail("wrong_editor_\(engine.rawValue)") }
      let value = "fixture-only-\(engine.rawValue)"
      input.text = value; input.sendActions(for: .editingChanged)
      try press("保存密钥", in: editor.view)
      try await wait { controller.presentedViewController == nil }
      guard keys["com.yuxino.osu.\(engine.rawValue)"] == value, key == "fixture-only-key",
            primary.configuration?.title == "开始听" else { throw fail("key_crossed_services_\(engine.rawValue)") }
    }
    guard keys.count == 3, saves == 4 else { throw fail("missing_distinct_credentials") }
    settings.sendActions(for: .touchUpInside)
    try await wait { controller.presentedViewController != nil }
    let page = controller.presentedViewController!
    let details: UILabel = try find("settings.serviceStatus", in: page.view)
    let sample: UIView = try find("settings.paidSample", in: page.view)
    guard details.text?.contains(SubtitleEngine.gemini.model) == true, details.text?.contains("Google Gemini") == true,
          sample.isHidden else { throw fail("wrong_gemini_settings") }
    try press("Gemini 密钥", in: page.view)
    try await wait { page.presentedViewController is UINavigationController }
    let editor = (page.presentedViewController as! UINavigationController).topViewController!
    try press("移除已保存密钥", in: editor.view)
    try press("确认移除", in: editor.view)
    try await wait { page.presentedViewController == nil }
    guard keys.count == 2, keys["com.yuxino.osu.gemini"] == nil, keys["com.yuxino.osu.openai"] == "fixture-only-openai",
          key == "fixture-only-key", primary.configuration?.title == "添加 Gemini 密钥" else { throw fail("remove_crossed_services") }
    try press("完成", in: page.view)
    try await wait { controller.presentedViewController == nil }
    service.selectedSegmentIndex = 2; service.sendActions(for: .valueChanged)
    guard primary.configuration?.title == "开始听", target.configuration?.title == LanguageSelection.display("en") else { throw fail("openai_not_restored") }
    service.selectedSegmentIndex = 0; service.sendActions(for: .valueChanged)
    guard primary.configuration?.title == "开始听", source.isEnabled, target.configuration?.title == "简体中文",
          keyReads == 0, broadcasts == 0, cloudClients == 0 else { throw fail("selection_touched_live_service") }
  }
  private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
  private func find<T: UIView>(_ id: String, in view: UIView) throws -> T {
    guard let result = descendants(view).first(where: { $0.accessibilityIdentifier == id }) as? T else { throw fail("missing_" + id) }; return result
  }
  private func press(_ title: String, in view: UIView) throws {
    guard let button = descendants(view).compactMap({ $0 as? UIButton }).first(where: { $0.configuration?.title == title && $0.isEnabled && !$0.isHidden }) else { throw fail("missing_action_" + title) }
    button.sendActions(for: .touchUpInside)
  }
  private func wait(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(4)
    while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
    guard condition() else { throw fail("interaction_timeout") }
    try await Task.sleep(nanoseconds: 400_000_000)
  }
  private func fail(_ name: String) -> NSError { NSError(domain: name, code: 1) }
}
