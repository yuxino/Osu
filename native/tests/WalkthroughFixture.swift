import UIKit

// Installed only in the simulator harness. Capture its own window, never the
// screen, keyboard windows or any other app. No credential is entered or read.
@MainActor enum WalkthroughFixture {
  private struct Failure: Error { let step: String }
  private static func require(_ condition: Bool, _ step: String) throws {
    if !condition { throw Failure(step: step) }
  }
  private static func wait(_ step: String, until: () -> Bool) async throws {
    for _ in 0..<160 {
      if until() { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw Failure(step: step)
  }
  private static func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }
  private static func find<T: UIView>(_ id: String, in view: UIView) throws -> T {
    guard let item = descendants(view).first(where: { $0.accessibilityIdentifier == id }) as? T else {
      throw Failure(step: "missing_" + id)
    }
    return item
  }
  private static func reveal(_ view: UIView) {
    view.window?.layoutIfNeeded()
    var parent = view.superview
    while let current = parent {
      if let scroll = current as? UIScrollView {
        let frame = view.convert(view.bounds, to: scroll).insetBy(dx: 0, dy: -8)
        scroll.scrollRectToVisible(frame, animated: false)
        scroll.layoutIfNeeded()
      }
      parent = current.superview
    }
  }
  private static func tap(_ id: String, in view: UIView) throws {
    let button: UIButton = try find(id, in: view)
    reveal(button)
    try require(button.window != nil && button.isEnabled && !button.isHidden, "disabled_" + id)
    button.sendActions(for: .touchUpInside)
  }
  private static func change(_ control: UISegmentedControl, to index: Int) throws {
    reveal(control)
    try require(control.isEnabled && index < control.numberOfSegments && control.isEnabledForSegment(at: index), "segment_unavailable")
    control.selectedSegmentIndex = index
    control.sendActions(for: .valueChanged)
  }
  private static func presented(_ host: UIViewController) async throws -> UIViewController {
    try await wait("presentation_timeout") {
      guard let page = host.presentedViewController else { return false }
      return page.viewIfLoaded?.window != nil && !page.isBeingPresented && page.transitionCoordinator == nil
    }
    guard let page = host.presentedViewController else { throw Failure(step: "missing_sheet") }
    return (page as? UINavigationController)?.topViewController ?? page
  }
  private static func choose(_ id: String, picker: LanguagePicker) throws {
    let table = picker.tableView!
    table.layoutIfNeeded()
    guard let cell = table.visibleCells.first(where: { $0.accessibilityIdentifier == "language.choice." + id }),
          let path = table.indexPath(for: cell),
          table.delegate?.tableView?(table, willSelectRowAt: path) == path else {
      throw Failure(step: "missing_language_" + id)
    }
    table.selectRow(at: path, animated: false, scrollPosition: .none)
    table.delegate?.tableView?(table, didSelectRowAt: path)
  }

  static func run(_ controller: MimiPrototypeController, completion: @escaping (Bool, String) -> Void) {
    Task { @MainActor in
      do {
        try await wait("window_inactive") {
          UIApplication.shared.applicationState == .active && controller.viewIfLoaded?.window?.isKeyWindow == true
        }
        guard let window = controller.view.window, window.rootViewController === controller else {
          throw Failure(step: "unexpected_root")
        }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
          .appendingPathComponent("walkthrough", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        @MainActor func capture(_ name: String, showing control: UIView? = nil) async throws {
          window.endEditing(true)
          window.layoutIfNeeded()
          // Let the 360 ms caption animation and UIKit control transitions settle.
          try await Task.sleep(nanoseconds: 480_000_000)
          if let control {
            reveal(control)
            let scroll: UIScrollView = try find("home.scroll", in: controller.view)
            let frame = control.convert(control.bounds, to: scroll)
            try require(scroll.contentSize.width == scroll.bounds.width && scroll.bounds.insetBy(dx: -1, dy: -1).contains(frame),
                        "obscured_\(name)_\(frame)_\(scroll.bounds)_\(scroll.contentSize)")
          }
          try require(UIApplication.shared.applicationState == .active && window.isKeyWindow, "inactive_" + name)
          let fields = descendants(window).compactMap { $0 as? UITextField }
          try require(fields.allSatisfy { !$0.isFirstResponder && (!$0.isSecureTextEntry || ($0.text ?? "").isEmpty) }, "unsafe_capture")
          try autoreleasepool {
            var complete = false
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
              complete = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard complete, let data = image.pngData() else { throw Failure(step: "capture_" + name) }
            try data.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
          }
        }

        let home = controller.view!
        let engine: UISegmentedControl = try find("home.engine", in: home)
        let size: UISegmentedControl = try find("home.captionSize", in: home)
        let demo: UIView = try find("example.captions", in: home)
        let target: UIButton = try find("home.target", in: home)
        try require(engine.selectedSegmentIndex == 0 && demo.isHidden, "unexpected_home")
        try await capture("01-home", showing: engine)
        try tap("home.example", in: home)
        try tap("home.original", in: home)
        reveal(demo)
        try require(!demo.isHidden && demo.accessibilityValue?.contains("次は、海の見える駅です。\n下一站，能看见海。") == true, "example_not_bilingual")
        try await capture("02-example")
        try tap("home.example.pause", in: home)
        try tap("home.example.next", in: home)
        try change(size, to: CaptionSize.large.rawValue)
        let pause: UIButton = try find("home.example.pause", in: home)
        try require(pause.accessibilityLabel == "继续示例" && demo.accessibilityValue?.contains("请看右边的车窗。") == true &&
                    CaptionSize.saved(in: .standard) == .large, "example_not_paused_large")
        try await capture("03-paused-large")
        try tap("home.example", in: home)
        try change(engine, to: 2)
        try tap("home.primary", in: home)
        let editor = try await presented(controller)
        let input: UITextField = try find("credential.input", in: editor.view)
        let model: UILabel = try find("credential.model", in: editor.view)
        try require((input.text ?? "").isEmpty && model.text == SubtitleEngine.openAI.model, "unexpected_editor")
        try await capture("04-openai-key")
        guard let item = editor.navigationItem.leftBarButtonItem, let action = item.action,
              UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil) else {
          throw Failure(step: "missing_cancel")
        }
        try await wait("cancel_timeout") { controller.presentedViewController == nil }
        try change(engine, to: 3)
        reveal(target)
        try await capture("05-gemini", showing: target)
        try tap("home.target", in: home)
        guard let picker = try await presented(controller) as? LanguagePicker,
              let search = picker.tableView.tableHeaderView as? UISearchBar else { throw Failure(step: "missing_picker") }
        try require(picker.tableView.numberOfRows(inSection: 0) == SubtitleEngine.gemini.targets.count, "incomplete_catalog")
        try await capture("06-languages")
        search.text = "French"
        search.delegate?.searchBar?(search, textDidChange: "French")
        try await wait("search_timeout") { picker.tableView.numberOfRows(inSection: 0) == 1 }
        try await capture("07-french-search")
        try choose("fr", picker: picker)
        try await wait("french_not_selected") {
          controller.presentedViewController == nil && target.configuration?.title == LanguageSelection.display("fr") &&
          UserDefaults.standard.string(forKey: "mimi.gemini.target") == "fr"
        }
        let preview: UIView = try find("live.captions", in: home)
        try require(preview.accessibilityValue?.contains("Au prochain arrêt") == true, "example_language_did_not_follow_target")
        try await capture("08-french-selected")
        try change(engine, to: 1)
        try tap("home.target", in: home)
        guard let apple = try await presented(controller) as? LanguagePicker else { throw Failure(step: "missing_apple_picker") }
        apple.tableView.setContentOffset(CGPoint(x: 0, y: -apple.tableView.adjustedContentInset.top), animated: false)
        try choose("original", picker: apple)
        try await wait("original_not_selected") { controller.presentedViewController == nil && target.configuration?.title == "仅原文" }
        try require(preview.accessibilityValue == "次は、海の見える駅です。", "apple_source_only_example")
        reveal(target)
        try await capture("09-apple-original", showing: target)
        try tap("home.settings", in: home)
        let settings = try await presented(controller)
        let status: UILabel = try find("settings.serviceStatus", in: settings.view)
        try require(status.text?.contains("原文") == true, "wrong_local_settings")
        try await capture("10-settings")
        completion(true, "walkthrough_ten_app_window_captures")
      } catch let failure as Failure { completion(false, failure.step) }
      catch { completion(false, "walkthrough_capture_error") }
    }
  }
}
