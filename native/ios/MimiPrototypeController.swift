import UIKit
import AVFoundation
import ReplayKit
import Speech
import SwiftUI
import Translation

private struct LanguageDownloadView: View {
  let selection: LanguageSelection
  var done: (Bool) -> Void
  @State private var message = "系统将检查资源；下载需要网络与系统确认。"
  var body: some View {
    VStack(spacing: 24) {
      Text("准备本地翻译").font(.title2.bold())
      Text("\(LanguageSelection.display(selection.source)) → \(LanguageSelection.display(selection.target))")
      Text(message).multilineTextAlignment(.center)
      Button("关闭") { done(false) }
    }.padding(32)
    .translationTask(source: selection.sourceLanguage, target: selection.targetLanguage) { session in
      do { try await session.prepareTranslation(); guard !Task.isCancelled else { return }; done(true) }
      catch {
        DiagnosticStore.shared.record("translation", "download_failed", error: error)
        message = "语言包准备未完成。可关闭后重试，并在诊断中查看错误代码。"
      }
    }
  }
}

private extension SubtitleEngine {
  var languagePrefix: String { isCloud ? "mimi.\(rawValue)." : "mimi." }
  var savedLanguages: LanguageSelection {
    let source = UserDefaults.standard.string(forKey: languagePrefix + "source")
    let target = UserDefaults.standard.string(forKey: languagePrefix + "target")
    if !isCloud { return LanguageSelection(source: source ?? "ja-JP", target: target ?? "zh-Hans").localSelection }
    return LanguageSelection(source: source.flatMap { sources.contains($0) ? $0 : nil } ?? "auto",
                             target: target.flatMap { targets.contains($0) ? $0 : nil } ?? "zh")
  }
}

private extension LanguageSelection {
  static func subtitleTitle(_ id: String) -> String {
    switch id {
    case "": return "仅原文"
    case "zh": return "简体中文"
    case "zh_tw": return "繁体中文"
    default: return display(id)
    }
  }
}

final class MimiPrototypeController: UIViewController {
  private var engine: SubtitleEngine = .alibaba
  private static let engines: [SubtitleEngine] = [.alibaba, .apple, .openAI, .gemini]
  private let engineSwitch = UISegmentedControl(items: MimiPrototypeController.engines.map(\.displayName))
  private let captionSizes = UISegmentedControl(items: CaptionSize.allCases.map(\.title))
  private let example = CaptionExample()
  private lazy var transport = ExampleTransport(sample: example)
  private var sourceChoices: [LanguagePicker.Choice] = []
  private var targetChoices: [LanguagePicker.Choice] = []
  private var hasSession = false
  private var statusBeforePreview: String?
  private let engineDetail = UILabel()
  private var exampleButton: UIButton!
  private let previewTitle = UILabel()
  private let previewHeading = UIStackView()
  private var previewActionWidths: [NSLayoutConstraint] = []
  private var keyButton: UIButton!
  private var localRefreshButton: UIButton!
  private var cloud: RealtimeClient?
  private var cloudRetryWork: DispatchWorkItem?
  private var cloudRecoveryAttempts = 0
  private let makeCloudClient: @MainActor (SubtitleEngine) -> RealtimeClient
  private let credentials: CloudCredentials
  private var needsCredential: Bool {
    engine.isCloud && (try? credentials.isPresent(engine.credentialService)) != true
  }
  private let requestBroadcast: (() -> Bool)?
  private let broadcastPicker = SystemBroadcastPicker()
  private var broadcastRequested = false
  private var cloudBytes = 0
  private var sampleButton: UIButton!
  private var longSampleButton: UIButton!
  private let sampleTest = CloudSampleTest()
  private var sampleData = Data()
  private var sampleOffset = 0
  private var sampleTimer: Timer?
  private var testingSample = false, finishing = false
  private var sourceFinals = 0, translationFinals = 0
  private var sampleRepeats = 1
  private var settingsPage: UIViewController?
  private let originalSwitch = UISwitch()
  private let originalHint = UILabel()
  private let serviceHint = UILabel()
  private let phaseTitle = UILabel()
  private var originalButton: UIButton!
  private var secondaryButton: UIButton!
  private let cloudTestSection = UIStackView()
  private let diagnosticFeedback = UILabel()
  private var copyDiagnosticsButton: UIButton!
  private var pipButton: UIButton!
  // Retired dynamic island builds (≤17) could leave host-visible activities;
  // end those leftovers at launch. See docs/dynamic-island-retirement.md.
  private let islandCleanup = SubtitleActivity()
  private var capture = CaptureReadiness()
  private var lastCaptureState = CaptureReadiness.State.idle
  private var mediaActive = false
  private var captureHandoffTask: UIBackgroundTaskIdentifier = .invalid
  private var finishBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  private let backgroundTasks: BackgroundTaskProvider
  private let picture: SubtitlePicture
  private let receiver = AudioReceiver()
  private let log = DiagnosticStore.shared
  private var audioDelivery: PCMDeliveryBuffer?
  private let status = UILabel(), transcript = UILabel(), translation = UILabel(), counts = UILabel(), languageStatus = UILabel()
  private let sourceButton = UIButton(type: .system), targetButton = UIButton(type: .system)
  private let languageRow = UIStackView()
  private lazy var sourceWidth = sourceButton.widthAnchor.constraint(equalToConstant: 0)
  private var startButton: UIButton!
  private let localButton = UIButton(type: .system)
  private let primaryRow = UIStackView()
  private var localPermission: SFSpeechRecognizerAuthorizationStatus {
    engine == .apple ? SFSpeechRecognizer.authorizationStatus() : .notDetermined
  }
  private var selection = LanguageSelection(source: "auto", target: "zh")
  private var pairState = PairReadiness.checking
  private var localSources: Set<String> = []
  private var catalogRevision = 0
  private var catalogTask: Task<Void, Never>?
  private var startPending = false
  private var downloading = false
  private var observers: [NSObjectProtocol] = []
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var recognition: SFSpeechRecognitionTask?
  private var recognizer: SFSpeechRecognizer?
  private var translator: TranslationSession?
  private var translationWork: Task<Void, Never>?
  private var running = false
  private var generation = 0, recognitionGeneration = 0
  private var receivedFrames = 0, recognitionUpdates = 0, translationUpdates = 0, recognitionRestarts = 0
  private var seconds = 0.0, peak = 0.0, translationMS = 0.0
  private var appleStream: AppleCaptionStream?
  private var heartbeat: Timer?
  private var lastAudio = Date.distantPast, lastRotation = Date(), sessionStarted = Date(), lastJournal = Date.distantPast
  private var translationBusy = false

  // The isolated simulator harness substitutes an in-memory socket and dummy key.
  // Normal app startup uses the fixed provider endpoint and device Keychain.
  init(cloudClient: @escaping @MainActor (SubtitleEngine) -> RealtimeClient = { RealtimeClient(engine: $0) },
       credentials: CloudCredentials = .keychain, requestBroadcast: (() -> Bool)? = nil,
       picture: SubtitlePicture = SubtitlePicture(), backgroundTasks: BackgroundTaskProvider? = nil) {
    SubtitleDefaults.migrate(.standard)
    engine = SubtitleEngine(rawValue: UserDefaults.standard.string(forKey: "mimi.engine") ?? "alibaba") ?? .alibaba
    selection = engine.savedLanguages
    self.makeCloudClient = cloudClient
    self.credentials = credentials
    self.requestBroadcast = requestBroadcast
    self.picture = picture; self.backgroundTasks = backgroundTasks ?? .application
    super.init(nibName: nil, bundle: nil)
    picture.captionSize = .saved(in: .standard)
    picture.showsOriginal = UserDefaults.standard.bool(forKey: "osu.showOriginalSubtitles")
  }
  required init?(coder: NSCoder) { fatalError("Use init()") }

  override func viewDidLoad() {
    super.viewDidLoad()
    if log.previousWasRunning() { log.record("session", "previous_interrupted_unknown_cause") }
    log.record("app", "opened")
    log.snapshot(running: false, pip: false, metrics: [:])
    buildHome(); broadcastPicker.attach(to: view)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: MimiPrototypeController, _: UITraitCollection) in
      controller.updateLanguageLayout()
    }
    picture.onStatus = { [weak self] text in
      guard let self, self.capture.connected else { return }
      switch self.lastCaptureState {
      case .waitingForAudio, .silent, .paused: self.setStatus(self.lastCaptureState.message + "\n" + text)
      default: self.setStatus(text)
      }
    }
    picture.onEvent = { [weak self] event, error in
      self?.log.record("pip", event, error: error)
      if event == "started" { self?.endCaptureHandoff() }; self?.updateControls()
    }
    for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification, AVAudioSession.interruptionNotification, UIContentSizeCategory.didChangeNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        guard let self else { return }
        if note.name == UIContentSizeCategory.didChangeNotification {
          MainActor.assumeIsolated { self.picture.showStill(); self.example.picture.showStill() }
          return
        }
        if note.name == UIApplication.didEnterBackgroundNotification { self.stopExample() }
        if note.name == AVAudioSession.interruptionNotification {
          // The broadcast and cloud session are independent of the render
          // session; keep capture alive and let the window re-acquire itself.
          let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
          if type == .began {
            self.log.record("audio", "interrupted")
            if self.mediaActive { self.setStatus("音频被其他播放暂时接管，收音继续；字幕小窗会自动恢复。") }
          } else if type == .ended, self.mediaActive {
            try? AVAudioSession.sharedInstance().setActive(true)
          }
        } else {
          let foreground = note.name == UIApplication.didBecomeActiveNotification
          self.log.record("app", foreground ? "foreground" : "background")
          if foreground && !self.running && !self.startPending && !self.downloading { self.refreshLanguages() }
          if foreground && self.running && !self.testingSample && !self.finishing && !self.capture.connected {
            self.beginCaptureHandoff()
            do {
              if try self.receiver.refreshUnconnectedListener() { self.capture.start(); self.updateCaptureStatus(); self.log.record("transport", "listener_refreshed_after_resume") }
              // Returning from a dismissed system panel must not reopen it.
            } catch { self.stopSession(reason: "receiver_resume_failed"); self.setStatus("无法恢复收音连接，请重新开始。") }
          }
        }
      })
    }
    picture.showStill(); refreshLanguages()
  }
  deinit { observers.forEach(NotificationCenter.default.removeObserver); catalogTask?.cancel() }
  override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); if !running { picture.showStill() } }
  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    updateLanguageLayout()
  }
  override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); picture.layout() }
  private func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular) -> UILabel {
    let l = UILabel(); l.text = text; l.numberOfLines = 0
    l.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: size, weight: weight)); l.adjustsFontForContentSizeCategory = true
    return l
  }
  private func configureChoice(_ b: UIButton, language: Bool = false) {
    var c = UIButton.Configuration.plain()
    c.baseForegroundColor = OsuTheme.ink; c.background.backgroundColor = OsuTheme.surface
    c.background.cornerRadius = 18; c.background.strokeColor = OsuTheme.line; c.background.strokeWidth = 0.5
    c.contentInsets = .init(top: 16, leading: 16, bottom: 16, trailing: 16); c.cornerStyle = .fixed; c.titleAlignment = .leading; c.titlePadding = 4
    c.image = UIImage(systemName: "chevron.down"); c.imagePlacement = .trailing; c.imagePadding = 10; c.preferredSymbolConfigurationForImage = .init(pointSize: 11, weight: .semibold)
    b.configuration = c
    b.configurationUpdateHandler = { button in
      guard var config = button.configuration else { return }
      let enabled = button.isEnabled
      config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
        var value = attributes
        value.foregroundColor = enabled ? OsuTheme.ink : OsuTheme.muted
        let font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        value.font = language ? UIFontMetrics.default.scaledFont(for: font, maximumPointSize: 22) : UIFontMetrics.default.scaledFont(for: font)
        return value
      }
      config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
        var value = attributes
        value.foregroundColor = OsuTheme.muted
        if language { value.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13), maximumPointSize: 17) }
        return value
      }
      button.configuration = config
    }
    b.showsMenuAsPrimaryAction = false; b.contentHorizontalAlignment = .leading
    let touchHeight = b.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
    touchHeight.priority = .init(999); touchHeight.isActive = true
  }
  private func button(_ title: String, _ action: Selector) -> UIButton {
    let b = UIButton(type: .system); configureChoice(b); b.showsMenuAsPrimaryAction = false; b.configuration?.image = nil
    b.configuration?.title = title; b.addTarget(self, action: action, for: .touchUpInside); return b
  }
  private func pageStack(in host: UIView, top: CGFloat = 20, below header: UIView? = nil, above footer: UIView? = nil) -> UIStackView {
    let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(scroll)
    scroll.clipsToBounds = true
    if header != nil { scroll.accessibilityIdentifier = "home.scroll" }
    NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo: header?.bottomAnchor ?? host.safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: footer?.topAnchor ?? host.safeAreaLayoutGuide.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor)])
    let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 22; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
    // The content guide needs a real width for focus-driven scrolling to
    // reveal a control below the fold, even on a vertically scrolling page.
    NSLayoutConstraint.activate([
      scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: top),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24)
    ])
    return stack
  }
  private func buildHome() {
    view.backgroundColor = OsuTheme.background; view.tintColor = OsuTheme.accent
    let header = UIStackView(); header.axis = .horizontal; header.alignment = .center; header.spacing = 8
    header.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(header)
    let character = UIImageView(image: LyricsPainter.character); character.contentMode = .scaleAspectFit; character.isAccessibilityElement = false
    character.widthAnchor.constraint(equalToConstant: 42).isActive = true; character.heightAnchor.constraint(equalToConstant: 42).isActive = true; header.addArrangedSubview(character)
    let title = label("Osu", size: 32, weight: .semibold)
    // The wordmark is artwork; leave room for enlarged functional text below it.
    let brandFont = UIFont.systemFont(ofSize: 32, weight: .semibold)
    title.font = brandFont.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 32) } ?? brandFont
    title.adjustsFontForContentSizeCategory = false
    title.textColor = OsuTheme.ink
    header.addArrangedSubview(title)
    phaseTitle.font = .systemFont(ofSize: 13, weight: .medium)
    phaseTitle.textColor = OsuTheme.muted
    phaseTitle.setContentCompressionResistancePriority(.required, for: .horizontal)
    phaseTitle.accessibilityIdentifier = "home.phase"
    phaseTitle.accessibilityTraits.insert(.updatesFrequently)
    header.addArrangedSubview(phaseTitle)
    let settings = button("", #selector(openSettings)); settings.configurationUpdateHandler = nil; settings.configuration = .tinted(); settings.configuration?.cornerStyle = .capsule; settings.configuration?.image = UIImage(systemName: "slider.horizontal.3"); settings.tintColor = OsuTheme.accent; settings.accessibilityLabel = "设置"; settings.accessibilityIdentifier = "home.settings"
    settings.contentHorizontalAlignment = .center
    settings.configuration?.contentInsets = .zero; settings.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 20, weight: .regular)
    settings.widthAnchor.constraint(equalToConstant: 46).isActive = true; header.addArrangedSubview(settings)
    NSLayoutConstraint.activate([header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12), header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)])

    let footer = UIStackView(); footer.axis = .vertical; footer.spacing = 8; footer.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(footer)
    startButton = button("开始听", #selector(primaryPressed))
    var primary = UIButton.Configuration.filled()
    primary.baseBackgroundColor = OsuTheme.accent
    primary.baseForegroundColor = OsuTheme.onAccent
    primary.cornerStyle = .fixed
    primary.background.cornerRadius = 20
    primary.preferredSymbolConfigurationForImage = .init(pointSize: 20, weight: .medium)
    primary.imagePadding = 10
    startButton.configurationUpdateHandler = nil
    startButton.configuration = primary
    startButton.accessibilityIdentifier = "home.primary"
    startButton.contentHorizontalAlignment = .center
    primaryRow.addArrangedSubview(startButton)
    var local = primary
    local.title = "Apple 本地"
    local.subtitle = "免密钥听其他 App"
    local.titleAlignment = .center
    local.contentInsets = .init(top: 10, leading: 4, bottom: 10, trailing: 4)
    local.titleTextAttributesTransformer = Self.choiceTitle
    local.subtitleTextAttributesTransformer = .init { attributes in
      var result = attributes
      result.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12), maximumPointSize: 15)
      return result
    }
    localButton.configuration = local
    localButton.accessibilityIdentifier = "home.local"
    localButton.accessibilityHint = "切换到 Apple 本地，选择语言后再开始收音"
    localButton.addTarget(self, action: #selector(chooseLocal), for: .touchUpInside)
    primaryRow.insertArrangedSubview(localButton, at: 0)
    primaryRow.spacing = 10
    primaryRow.distribution = .fillEqually
    footer.addArrangedSubview(primaryRow)
    secondaryButton = button("取消", #selector(stopPressed)); secondaryButton.configuration = .plain(); secondaryButton.contentHorizontalAlignment = .center; secondaryButton.tintColor = .label; secondaryButton.accessibilityIdentifier = "home.secondary"; footer.addArrangedSubview(secondaryButton)
    serviceHint.numberOfLines = 0; serviceHint.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12), maximumPointSize: 17); serviceHint.textColor = OsuTheme.muted; serviceHint.textAlignment = .center; footer.addArrangedSubview(serviceHint)
    footer.isLayoutMarginsRelativeArrangement = true; footer.directionalLayoutMargins.top = 10
    footer.setContentCompressionResistancePriority(.required, for: .vertical)
    NSLayoutConstraint.activate([footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12), footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)])

    let stack = pageStack(in: view, top: 12, below: header, above: footer)
    if let scroll = stack.superview { view.accessibilityElements = [header, scroll, footer] }
    stack.spacing = 14
    status.numberOfLines = 0; status.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 14), maximumPointSize: 22)
    status.textColor = OsuTheme.muted
    status.text = idleMessage
    status.accessibilityIdentifier = "home.status"
    serviceHint.accessibilityIdentifier = "home.serviceHint"
    picture.preview.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapPreview)))
    previewTitle.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 18, weight: .semibold), maximumPointSize: 27)
    previewTitle.adjustsFontForContentSizeCategory = true
    previewTitle.textColor = OsuTheme.ink
    previewTitle.numberOfLines = 0
    exampleButton = previewAction("home.example", #selector(toggleExample))
    exampleButton.configuration?.cornerStyle = .capsule
    exampleButton.configuration?.contentInsets = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
    exampleButton.configuration?.baseForegroundColor = OsuTheme.onAccent
    exampleButton.configuration?.background.backgroundColor = OsuTheme.accent
    exampleButton.accessibilityHint = "播放预写的双语对白，不会收音或使用翻译服务。"
    originalButton = previewAction("home.original", #selector(toggleOriginal))
    previewTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
    exampleButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    previewHeading.addArrangedSubview(previewTitle)
    previewHeading.addArrangedSubview(exampleButton)
    previewHeading.spacing = 8
    updateLanguageLayout()
    stack.addArrangedSubview(previewHeading); stack.setCustomSpacing(6, after: previewHeading)
    let previews = UIStackView(arrangedSubviews: [picture.preview, example.picture.preview])
    example.picture.preview.isHidden = true
    example.picture.preview.accessibilityIdentifier = "example.captions"
    picture.preview.accessibilityIdentifier = "live.captions"
    stack.addArrangedSubview(previews)
    stack.setCustomSpacing(6, after: previews)
    stack.addArrangedSubview(transport)
    stack.setCustomSpacing(2, after: transport)
    previews.heightAnchor.constraint(equalTo: previews.widthAnchor, multiplier: LyricsPainter.aspect).isActive = true
    captionSizes.selectedSegmentIndex = picture.captionSize.rawValue
    captionSizes.accessibilityIdentifier = "home.captionSize"
    captionSizes.accessibilityLabel = "字幕字号"
    captionSizes.addTarget(self, action: #selector(sizeChanged), for: .valueChanged)
    let typeIcon = UIImageView(image: UIImage(systemName: "textformat.size"))
    typeIcon.tintColor = OsuTheme.muted
    typeIcon.contentMode = .scaleAspectFit
    typeIcon.widthAnchor.constraint(equalToConstant: 26).isActive = true
    let sizeRow = UIStackView(arrangedSubviews: [originalButton, UIView(), typeIcon, captionSizes])
    sizeRow.alignment = .center; sizeRow.spacing = 8
    captionSizes.widthAnchor.constraint(equalTo: sizeRow.widthAnchor, multiplier: 0.44).isActive = true
    stack.addArrangedSubview(sizeRow)
    stack.setCustomSpacing(20, after: sizeRow)
    pipButton = button("显示字幕小窗", #selector(showPicture))
    pipButton.configurationUpdateHandler = nil; pipButton.configuration = .tinted()
    pipButton.configuration?.title = "显示字幕小窗"; pipButton.configuration?.image = UIImage(systemName: "pip.enter")
    pipButton.configuration?.imagePadding = 8; stack.addArrangedSubview(pipButton)
    let serviceTitle = label("翻译服务", size: 17, weight: .semibold); serviceTitle.textColor = OsuTheme.ink
    serviceTitle.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 27)
    let titleRow = UIStackView(arrangedSubviews: [serviceTitle, engineDetail])
    titleRow.alignment = .center
    engineDetail.font = .systemFont(ofSize: 13, weight: .medium); engineDetail.textColor = OsuTheme.muted
    engineDetail.textAlignment = .right
    stack.addArrangedSubview(titleRow)
    stack.setCustomSpacing(10, after: titleRow)
    engineSwitch.apportionsSegmentWidthsByContent = true
    engineSwitch.accessibilityIdentifier = "home.engine"; engineSwitch.accessibilityLabel = "翻译服务"
    engineSwitch.addTarget(self, action: #selector(engineChanged), for: .valueChanged)
    for segment in [engineSwitch, captionSizes] {
      segment.selectedSegmentTintColor = OsuTheme.accent
      segment.backgroundColor = OsuTheme.line.withAlphaComponent(0.62)
      segment.setTitleTextAttributes([.foregroundColor: OsuTheme.onAccent, .font: UIFont.systemFont(ofSize: 14, weight: .semibold)], for: .selected)
      segment.setTitleTextAttributes([.foregroundColor: OsuTheme.ink, .font: UIFont.systemFont(ofSize: 14, weight: .medium)], for: .normal)
      segment.heightAnchor.constraint(greaterThanOrEqualToConstant: segment === engineSwitch ? 44 : 36).isActive = true
    }
    stack.addArrangedSubview(engineSwitch)
    configureChoice(sourceButton, language: true); configureChoice(targetButton, language: true)
    sourceButton.accessibilityIdentifier = "home.source"; targetButton.accessibilityIdentifier = "home.target"
    sourceButton.addTarget(self, action: #selector(pickLanguage(_:)), for: .touchUpInside)
    targetButton.addTarget(self, action: #selector(pickLanguage(_:)), for: .touchUpInside)
    languageRow.spacing = 10; languageRow.addArrangedSubview(sourceButton); languageRow.addArrangedSubview(targetButton)
    stack.addArrangedSubview(languageRow)
    stack.addArrangedSubview(status)
    keyButton = button("", #selector(configureCloudKey))
    keyButton.accessibilityIdentifier = "settings.credential"
    languageStatus.accessibilityIdentifier = "settings.serviceStatus"
    keyButton.configuration?.image = UIImage(systemName: "chevron.right")
    localRefreshButton = button("重新检查本地语言", #selector(refreshPressed))
    originalSwitch.isOn = picture.showsOriginal; originalSwitch.onTintColor = OsuTheme.accent; originalSwitch.accessibilityLabel = "显示原文"
    originalSwitch.addTarget(self, action: #selector(originalVisibilityChanged), for: .valueChanged)
    originalHint.numberOfLines = 0; originalHint.font = UIFont.preferredFont(forTextStyle: .footnote); originalHint.adjustsFontForContentSizeCategory = true; originalHint.textColor = OsuTheme.muted
    languageStatus.numberOfLines = 0; languageStatus.font = UIFont.preferredFont(forTextStyle: .footnote); languageStatus.adjustsFontForContentSizeCategory = true; languageStatus.textColor = OsuTheme.muted
    counts.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); counts.numberOfLines = 0; counts.textColor = .secondaryLabel; counts.text = "尚未收到音频"
    sampleButton = button("测试日语同传", #selector(startSampleTest)); longSampleButton = button("连续测试 · 约一分钟", #selector(startLongSampleTest))
    cloudTestSection.accessibilityIdentifier = "settings.paidSample"; cloudTestSection.axis = .vertical; cloudTestSection.spacing = 16
    cloudTestSection.addArrangedSubview(sampleButton); cloudTestSection.addArrangedSubview(longSampleButton)
    cloudTestSection.addArrangedSubview(label("测试会把固定的日语合成语音发给阿里云并产生少量用量，不使用麦克风。", size: 12))
    diagnosticFeedback.numberOfLines = 0; diagnosticFeedback.font = UIFont.preferredFont(forTextStyle: .footnote); diagnosticFeedback.adjustsFontForContentSizeCategory = true; diagnosticFeedback.textColor = .secondaryLabel; diagnosticFeedback.isHidden = true
    copyDiagnosticsButton = button("复制诊断", #selector(copyDiagnostics))
    transcript.text = ""; translation.text = ""
  }
  private func previewAction(_ id: String, _ action: Selector) -> UIButton {
    let control = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.imagePadding = 5
    config.contentInsets = .init(top: 6, leading: 2, bottom: 6, trailing: 2)
    config.preferredSymbolConfigurationForImage = .init(pointSize: 14)
    config.baseForegroundColor = OsuTheme.accent
    config.titleTextAttributesTransformer = .init { attributes in
      var result = attributes
      result.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium), maximumPointSize: 20)
      return result
    }
    control.configuration = config
    control.accessibilityIdentifier = id
    control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    // UIButton may otherwise allocate two lines even with free space in the row.
    let width = control.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
    width.priority = .init(999) // Allow the stack to hide the demo during capture.
    width.isActive = true
    previewActionWidths.append(width)
    control.addTarget(self, action: action, for: .touchUpInside)
    return control
  }
  private static let primaryTitleFont = UIConfigurationTextAttributesTransformer { attributes in
    var result = attributes
    result.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 18, weight: .semibold), maximumPointSize: 27)
    return result
  }
  private static let choiceTitle = UIConfigurationTextAttributesTransformer { attributes in
    var result = attributes
    result.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 16, weight: .semibold), maximumPointSize: 18)
    return result
  }
  @objc private func chooseLocal() { chooseEngine(.apple) }
  @objc private func engineChanged() {
    let index = engineSwitch.selectedSegmentIndex
    guard Self.engines.indices.contains(index) else { return }
    chooseEngine(Self.engines[index])
  }
  @objc private func sizeChanged() {
    guard let size = CaptionSize(rawValue: captionSizes.selectedSegmentIndex) else { return }
    UISelectionFeedbackGenerator().selectionChanged()
    UserDefaults.standard.set(size.rawValue, forKey: CaptionSize.preference)
    picture.captionSize = size
    example.picture.captionSize = size
  }
  @objc private func tapPreview() {
    guard !hasSession else { return }
    toggleExample()
  }
  @objc private func toggleExample() {
    guard !running, !startPending, !downloading, !testingSample else { return }
    if example.playing { stopExample(); return }
    statusBeforePreview = status.text
    example.play(showsOriginal: picture.showsOriginal, size: picture.captionSize)
    updateControls()
  }
  private func stopExample() {
    guard example.playing else { return }
    example.stop()
    status.text = statusBeforePreview
    updateControls()
  }
  private func updateLanguageLayout() {
    let fontSize = min(20, UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15))
    let actionWidth = ceil(4 * fontSize) + 36
    for (index, width) in previewActionWidths.enumerated() {
      let required = actionWidth + (index == 0 ? 20 : 0)
      if width.constant != required { width.constant = required }
    }
    let stacked = view.bounds.width < 76 + previewTitle.intrinsicContentSize.width + actionWidth
    previewHeading.axis = stacked ? .vertical : .horizontal
    previewHeading.alignment = stacked ? .leading : .center
    // Let a long source borrow space from a short target before stacking.
    let available = view.bounds.width - 48 - languageRow.spacing
    let font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 22)
    func minimum(_ button: UIButton) -> CGFloat {
      let title = (button.configuration?.title ?? "") as NSString
      return ceil(title.size(withAttributes: [.font: font]).width) + 60
    }
    let source = minimum(sourceButton), target = minimum(targetButton)
    let stackedPair = source + target > available
    if stackedPair { sourceWidth.isActive = false }
    languageRow.axis = stackedPair ? .vertical : .horizontal
    if !stackedPair {
      let width = max(source, min(available / 2, available - target))
      if sourceWidth.constant != width { sourceWidth.constant = width }
      sourceWidth.isActive = true
    }
  }
  @objc private func primaryPressed() {
    if finishing { return }
    stopExample()
    if running && !capture.connected && !testingSample {
      broadcastRequested = true
      beginCaptureHandoff()
      do {
        if try receiver.refreshUnconnectedListener() { capture.start(); updateCaptureStatus() }
        else { openBroadcastPicker() }
      } catch { stopSession(reason: "receiver_retry_failed"); setStatus("无法准备收音，请重试。") }
    } else if running || startPending { stopPressed() }
    else if needsCredential { configureCloudKey() }
    else if engine == .apple && localSources.isEmpty { refreshLanguages() }
    else if engine == .apple && !localSources.contains(selection.source) { pickLanguage(sourceButton) }
    else if engine == .apple && localPermission == .denied {
      if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    else if engine == .apple && localPermission == .restricted { refreshLanguages() }
    else if engine == .apple && pairState == .needsDownload { prepareLanguages() }
    else if engine == .apple && !pairState.canStart { pickLanguage(targetButton) }
    else { startPressed() }
  }
  @objc private func showPicture() { guard running && mediaActive && !finishing && !testingSample else { return }; picture.start() }
  private func openBroadcastPicker() {
    guard broadcastRequested, running, !testingSample, !finishing, !capture.connected,
          capture.state(at: ProcessInfo.processInfo.systemUptime) == .needsBroadcast,
          presentedViewController == nil, UIApplication.shared.applicationState == .active else { return }
    // Consume each explicit request once, including an immediate retry after dismissal.
    broadcastRequested = false
    if requestBroadcast?() ?? broadcastPicker.present() { log.record("capture", "system_picker_requested") }
    else { setStatus("系统广播面板暂时无法打开，请重试。"); log.record("capture", "system_picker_unavailable") }
  }
  @objc private func openSettings() {
    guard presentedViewController == nil else { return }
    stopExample()
    let page = UIViewController(); page.view.backgroundColor = OsuTheme.background
    page.view.tintColor = OsuTheme.accent; settingsPage = page
    let done = button("完成", #selector(closeSettings)); done.setContentHuggingPriority(.required, for: .horizontal); done.setContentCompressionResistancePriority(.required, for: .horizontal)
    var doneStyle = UIButton.Configuration.filled()
    doneStyle.title = "完成"; doneStyle.baseBackgroundColor = OsuTheme.accent; doneStyle.baseForegroundColor = OsuTheme.onAccent
    doneStyle.cornerStyle = .capsule; doneStyle.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
    done.configurationUpdateHandler = nil; done.configuration = doneStyle
    let title = label("设置", size: 28, weight: .semibold); title.accessibilityTraits.insert(.header); title.textColor = OsuTheme.ink
    let heading = UIStackView(arrangedSubviews: [title, done]); heading.axis = .horizontal; heading.spacing = 24; heading.alignment = .center; heading.translatesAutoresizingMaskIntoConstraints = false; page.view.addSubview(heading)
    NSLayoutConstraint.activate([heading.topAnchor.constraint(equalTo: page.view.safeAreaLayoutGuide.topAnchor, constant: 24), heading.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: 24), heading.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -24)])
    let stack = pageStack(in: page.view, top: 20, below: heading)
    stack.spacing = 16
    func card(_ color: UIColor = OsuTheme.surface) -> UIStackView {
      let group = UIStackView(); group.axis = .vertical; group.spacing = 10
      group.backgroundColor = color; group.layer.cornerRadius = 20; group.layer.cornerCurve = .continuous
      group.isLayoutMarginsRelativeArrangement = true
      group.directionalLayoutMargins = .init(top: 16, leading: 18, bottom: 16, trailing: 18)
      stack.addArrangedSubview(group)
      return group
    }
    let service = card(OsuTheme.soft)
    let headingText = label(engine.isCloud ? "\(engine.displayName) · 云端翻译" : "Apple · 本地处理", size: 17, weight: .semibold)
    headingText.textColor = OsuTheme.accent; headingText.accessibilityTraits.insert(.header)
    service.addArrangedSubview(headingText)
    let source = selection.source == "auto" ? "自动识别" : LanguageSelection.display(selection.source)
    let languages = label("\(source) → \(LanguageSelection.subtitleTitle(selection.target))", size: 16, weight: .medium)
    languages.textColor = OsuTheme.ink; service.addArrangedSubview(languages)
    service.addArrangedSubview(languageStatus)
    for action in [keyButton!, localRefreshButton!] {
      action.configurationUpdateHandler = nil
      var style = UIButton.Configuration.filled()
      style.baseForegroundColor = OsuTheme.accent; style.baseBackgroundColor = OsuTheme.surface
      style.title = action.configuration?.title; style.subtitle = action.configuration?.subtitle
      style.titleAlignment = .leading; style.titlePadding = 4; style.cornerStyle = .large
      style.contentInsets = .init(top: 14, leading: 14, bottom: 14, trailing: 14)
      style.image = UIImage(systemName: action === keyButton ? "key" : "arrow.clockwise")
      style.imagePadding = 10; style.preferredSymbolConfigurationForImage = .init(pointSize: 16, weight: .medium)
      action.configuration = style; action.contentHorizontalAlignment = .leading
      service.addArrangedSubview(action)
    }
    let subtitles = card()
    let originalTitle = label("显示原文", size: 17, weight: .medium); originalTitle.textColor = OsuTheme.ink
    originalTitle.isAccessibilityElement = false
    let originalRow = UIStackView(arrangedSubviews: [originalTitle, originalSwitch]); originalRow.alignment = .center; originalRow.spacing = 16
    originalSwitch.setContentHuggingPriority(.required, for: .horizontal); originalSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
    subtitles.addArrangedSubview(originalRow); subtitles.addArrangedSubview(originalHint)
    let usage = label("首页可切换服务和字幕语言。OpenAI 和 Gemini 自动识别声音，Apple 本地需手动选择。每种服务会记住上次使用的语言。\n\n点「开始听」，在系统面板选择 Osu Audio 并确认「开始广播」。字幕小窗出现后，回到原 App 继续播放。结束时回到 Osu 点「停止」。仅关闭小窗仍可能继续收音和计费。\n\n视频请留在原 App 内播放，iPhone 的视频小窗会替换字幕小窗。广播期间请关闭 iPhone 镜像。\n\nOsu 只处理 App 声音，丢弃视频和麦克风数据，不保存录音或字幕。部分受保护内容无法采集。", size: 15)
    usage.textColor = OsuTheme.muted
    let more = card()
    addDisclosure("使用与隐私", content: usage, to: more)
    let diagnostics = UIStackView(); diagnostics.axis = .vertical; diagnostics.spacing = 16
    diagnostics.addArrangedSubview(cloudTestSection)
    copyDiagnosticsButton.configuration?.title = "复制诊断"
    diagnostics.addArrangedSubview(counts); diagnostics.addArrangedSubview(copyDiagnosticsButton); diagnostics.addArrangedSubview(button("导出诊断", #selector(exportDiagnostics)))
    diagnosticFeedback.text = nil; diagnosticFeedback.isHidden = true; diagnostics.addArrangedSubview(diagnosticFeedback)
    let privacy = label("诊断只包含时间、阶段、错误代码和计数，不含音频、字幕或密钥。", size: 12); privacy.textColor = .secondaryLabel; diagnostics.addArrangedSubview(privacy)
    #if targetEnvironment(simulator)
    diagnostics.addArrangedSubview(label("模拟器中的系统广播和语言资源不代表真机能力。", size: 12))
    #endif
    addDisclosure("检查与诊断", content: diagnostics, to: more)
    page.modalPresentationStyle = .pageSheet; page.sheetPresentationController?.prefersGrabberVisible = true
    present(page, animated: true); updateControls()
  }
  private func addDisclosure(_ title: String, content: UIView, to stack: UIStackView) {
    if !stack.arrangedSubviews.isEmpty {
      let divider = UIView(); divider.backgroundColor = OsuTheme.line
      divider.heightAnchor.constraint(equalToConstant: 1).isActive = true; stack.addArrangedSubview(divider)
    }
    let toggle = UIButton(type: .system)
    var config = UIButton.Configuration.plain(); config.title = title; config.baseForegroundColor = OsuTheme.ink; config.image = UIImage(systemName: "chevron.down"); config.imagePlacement = .trailing; config.imagePadding = 16; config.preferredSymbolConfigurationForImage = .init(pointSize: 12, weight: .semibold); config.contentInsets = .init(top: 12, leading: 0, bottom: 12, trailing: 0)
    toggle.configuration = config; toggle.contentHorizontalAlignment = .fill; toggle.accessibilityValue = "已收起"
    toggle.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    content.isHidden = true
    toggle.addAction(UIAction { [weak toggle, weak content] _ in
      guard let toggle, let content else { return }
      content.isHidden.toggle(); toggle.configuration?.image = UIImage(systemName: content.isHidden ? "chevron.down" : "chevron.up"); toggle.accessibilityValue = content.isHidden ? "已收起" : "已展开"
      UIAccessibility.post(notification: .layoutChanged, argument: toggle)
    }, for: .touchUpInside)
    stack.addArrangedSubview(toggle); stack.addArrangedSubview(content)
  }
  @objc private func closeSettings() { settingsPage?.dismiss(animated: true) }
  @objc private func originalVisibilityChanged() {
    picture.showsOriginal = originalSwitch.isOn
    example.picture.showsOriginal = originalSwitch.isOn
    UserDefaults.standard.set(originalSwitch.isOn, forKey: "osu.showOriginalSubtitles"); updateControls()
  }
  @objc private func toggleOriginal() { originalSwitch.isOn.toggle(); originalVisibilityChanged() }
  private func dismissSettingsThen(_ work: @escaping () -> Void) { if let page = settingsPage, page.presentingViewController != nil { page.dismiss(animated: true, completion: work) } else { work() } }
  private var presenter: UIViewController { if let page = settingsPage, page.presentingViewController != nil { return page }; return self }
  private var idleMessage: String {
    if engine == .apple { return "选好声音语言。只想看原文时，字幕选「仅原文」。" }
    return needsCredential ? "播放示例只演示字幕效果，不收音。" : "开始广播后，回到原来的 App 继续播放。"
  }
  private func chooseEngine(_ value: SubtitleEngine) {
    guard !running && !startPending && !downloading else { return }
    stopExample()
    UISelectionFeedbackGenerator().selectionChanged()
    engine = value; UserDefaults.standard.set(value.rawValue, forKey: "mimi.engine")
    selection = value.savedLanguages
    setStatus(idleMessage)
    translator = nil; refreshLanguages()
  }
  @objc private func configureCloudKey() {
    guard engine.isCloud, !running && !startPending && !downloading, presenter.presentedViewController == nil else { return }
    let service = engine.credentialService
    let hasKey: Bool
    do { hasKey = try credentials.isPresent(service) }
    catch { setStatus("系统钥匙串暂不可用，请解锁设备后重试。"); return }
    let editor = CloudCredentialController(engine: engine, hasSavedKey: hasKey,
      save: { [credentials] in try credentials.save($0, service) },
      remove: { [credentials] in try credentials.remove(service) }) { [weak self] saved in
      guard let self else { return }
      self.setStatus(saved ? "密钥已保存在本机。准备好了就开始。" : "已移除 \(self.engine.credentialTitle)。")
      self.log.record("credential", saved ? "saved" : "removed"); self.updateControls()
    }
    let navigation = UINavigationController(rootViewController: editor); navigation.modalPresentationStyle = .pageSheet
    navigation.sheetPresentationController?.detents = [.large()]; navigation.sheetPresentationController?.prefersGrabberVisible = true
    presenter.present(navigation, animated: true)
  }
  @objc private func startSampleTest() {
    guard !running && !startPending && engine == .alibaba && ["auto", "ja"].contains(selection.source) else { return }
    sampleRepeats = 1; testingSample = true; dismissSettingsThen { [weak self] in self?.startCloud() }
  }
  @objc private func startLongSampleTest() {
    guard !running && !startPending && engine == .alibaba && ["auto", "ja"].contains(selection.source) && AlibabaProtocol.valid(source: selection.source, target: selection.target) else { return }
    sampleRepeats = 6; testingSample = true; dismissSettingsThen { [weak self] in self?.startCloud() }
  }
  private func beginSample() {
    let epoch = generation
    log.record("cloud", "synthetic_sample_preparing"); setStatus("正在准备固定日语合成语音；此测试不采集浏览器或麦克风。")
    sampleTest.prepare { [weak self] data in
      guard let self, self.running, !self.finishing, self.generation == epoch else { return }
      guard let data else { self.stopSession(reason: "sample_unavailable"); self.setStatus("无法生成日语测试语音；可用真机广播或稍后重试。"); return }
      self.sampleData = data + Data(repeating: 0, count: 32000); self.sampleOffset = 0
      self.log.record("cloud", "synthetic_sample_uploading"); self.setStatus("正在测试日语同传…")
      self.sampleTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
        Task { @MainActor [weak self] in
        guard let self, self.running, !self.finishing, self.generation == epoch else { return }
        if self.sampleOffset >= self.sampleData.count && self.sampleRepeats > 1 { self.sampleRepeats -= 1; self.sampleOffset = 0 }
        guard self.sampleOffset < self.sampleData.count else {
          self.sampleTimer?.invalidate(); self.sampleTimer = nil; self.sampleData.removeAll()
          self.log.record("cloud", "synthetic_sample_sent")
          self.finishSession(reason: "sample_complete")
          return
        }
        let end = min(self.sampleOffset + 3200, self.sampleData.count)
        let chunk = self.sampleData.subdata(in: self.sampleOffset..<end); self.sampleOffset = end
        self.cloud?.append(chunk); self.receivedFrames += 1; self.seconds += Double(chunk.count) / 32000; self.lastAudio = Date()
        }
      }
    }
  }
  private func startCloud() {
    do {
      guard engine.isCloud, try credentials.isPresent(engine.credentialService) else { testingSample = false; setStatus("\(engine.addKeyTitle)后就可以开始。"); configureCloudKey(); return }
      log.begin(source: selection.source, target: selection.target); log.snapshot(running: false, pip: false, metrics: [:])
      // Permission can take as long as the user needs. Keep only the local
      // receiver ready until the broadcast authenticates; an idle cloud socket
      // can otherwise expire before any app audio reaches it.
      if testingSample { startPending = true; generation += 1; connectCloud() }
      else { startSession() }
    } catch {
      testingSample = false; updateControls(); setStatus("无法读取 \(engine.credentialTitle)，请在设置中检查。"); log.record("cloud", "credential_unavailable")
    }
  }
  private func connectCloud() {
    guard cloud == nil, !finishing, (running && capture.connected) || (testingSample && startPending) else { return }
    do {
      guard engine.isCloud, let key = try credentials.read(engine.credentialService) else { throw RealtimeFailure.invalidConfiguration }
      startPending = true; updateControls(); setStatus("正在连接 \(engine.displayName)…"); log.record("cloud", "connecting")
      let client = makeCloudClient(engine); cloud = client
      // Providers can reuse item IDs after reconnecting. Keep the last
      // rendered line until another arrives, with distinct IDs per client.
      let stream = UUID().uuidString
      func scoped(_ id: String) -> String { id.isEmpty ? "" : stream + ":" + id }
      client.onReady = { [weak self, weak client] in
        guard let self, let client, self.cloud === client, self.startPending, !self.finishing else { return }
        self.log.record("cloud", "ready")
        if self.testingSample { self.startSession() }
        else {
          // The receiver and its queued audio already belong to this session.
          // Restarting it here would discard the first audio and invalidate callbacks.
          self.startPending = false; self.updateControls()
          let state = self.capture.state(at: ProcessInfo.processInfo.systemUptime)
          self.setStatus(self.cloudRecoveryAttempts > 0 && state == .receiving ? "翻译连接已恢复，正在收音。" : state.message)
        }
      }
      client.onSource = { [weak self, weak client] text, id, final in
        guard let self, let client, self.cloud === client, self.running else { return }
        self.recognitionUpdates += 1; self.transcript.text = text; self.picture.updateOriginal(text, id: scoped(id), final: final, stream: stream)
        if self.recognitionUpdates == 1 { self.log.record("cloud", "first_source") }
        if final { self.sourceFinals += 1; self.log.record("cloud", "source_final") }
      }
      client.onTranslation = { [weak self, weak client] text, id, final in
        guard let self, let client, self.cloud === client, self.running else { return }
        self.cloudRecoveryAttempts = 0
        self.translationUpdates += 1; self.translation.text = text; self.picture.updateTranslation(text, id: scoped(id), final: final, stream: stream)
        if self.translationUpdates == 1 { self.log.record("cloud", "first_translation") }
        if final { self.translationFinals += 1; self.log.record("cloud", "translation_final") }
      }
      client.onMetric = { [weak self, weak client] bytes in
        guard let self, let client, self.cloud === client else { return }
        self.cloudBytes += bytes
      }
      client.onFailure = { [weak self, weak client] failure in
        guard let self, let client, self.cloud === client else { return }
        self.log.record("cloud", "failed", metrics: ["code": Double(failure.rawValue)])
        if self.retryCloud(after: failure) { return }
        self.stopSession(reason: "cloud_failed")
        self.setStatus(failure == .authentication ? "\(self.engine.displayName) 鉴权失败，请检查 \(self.engine.keySource) 的 API Key。" : failure == .quota ? "\(self.engine.displayName) 额度不足或请求受限，请检查账户。" : "翻译连接未能恢复，收音已停止。请检查网络后重新开始。")
      }
      try client.start(key: key, source: selection.source, target: selection.target)
    } catch {
      log.record("cloud", "start_failed"); stopSession(reason: "cloud_start_failed"); setStatus("无法启动 \(engine.displayName)，请检查密钥和语言配置。")
    }
  }
  private func retryCloud(after failure: RealtimeFailure) -> Bool {
    guard (failure == .transport || failure == .timeout), running, capture.connected, !testingSample, !finishing,
          cloudRecoveryAttempts < 3 else { return false }
    cloudRecoveryAttempts += 1
    let attempt = cloudRecoveryAttempts, epoch = generation
    cloud?.stop(); cloud = nil
    startPending = true
    setStatus("翻译连接中断，正在重连（\(attempt)/3）…")
    updateControls()
    log.record("cloud", "reconnecting", metrics: ["attempt": Double(attempt)])
    cloudRetryWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.running, self.generation == epoch, self.capture.connected, !self.finishing else { return }
      self.cloudRetryWork = nil
      self.connectCloud()
    }
    cloudRetryWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt), execute: work)
    return true
  }
  private func updateControls() {
    let busy = running || startPending || downloading
    cloudTestSection.isHidden = engine != .alibaba
    localRefreshButton.isHidden = engine != .apple; localRefreshButton.isEnabled = !busy
    let originalOnly = engine == .apple && selection.target.isEmpty
    originalSwitch.isEnabled = !originalOnly
    originalHint.text = originalSwitch.isEnabled ? "在译文下方显示原文。" : "当前只显示原文，选择字幕语言后可使用此选项。"
    sampleButton.isEnabled = !busy && engine == .alibaba && ["auto", "ja"].contains(selection.source) && AlibabaProtocol.valid(source: selection.source, target: selection.target)
    sampleButton.configuration?.title = selection.source == "auto" ? "测试自动识别" : "测试日语同传"
    longSampleButton.isEnabled = sampleButton.isEnabled
    engineSwitch.isEnabled = !busy
    engineSwitch.selectedSegmentIndex = Self.engines.firstIndex(of: engine) ?? 0
    keyButton.isEnabled = !busy; keyButton.isHidden = !engine.isCloud
    let previewing = example.playing
    picture.preview.isHidden = previewing
    example.picture.preview.isHidden = !previewing
    previewTitle.text = previewing ? example.languageLabel : (busy ? "实时字幕" : (hasSession ? "字幕预览" : example.languageLabel))
    transport.isHidden = !previewing
    status.isHidden = previewing
    primaryRow.isHidden = previewing
    startButton.isHidden = previewing
    picture.preview.accessibilityHint = !hasSession && !busy ? "轻点播放离线示例" : nil
    engineDetail.text = engine.isCloud ? (engine == .alibaba ? "云端 · 北京" : "云端 · 自动识别") : "仅在本机处理"
    exampleButton.isHidden = busy
    exampleButton.configuration?.title = previewing ? "结束示例" : "播放示例"
    exampleButton.configuration?.image = UIImage(systemName: previewing ? "stop.fill" : "play.fill")
    let automaticOnly = engine.isCloud && engine.sources.count == 1
    sourceButton.isEnabled = !busy && !automaticOnly; targetButton.isEnabled = !busy
    sourceButton.configuration?.image = automaticOnly ? nil : UIImage(systemName: "chevron.down")
    let waiting = running && !testingSample && !capture.connected && !finishing
    languageRow.isHidden = waiting
    let preparing = waiting && capture.state(at: ProcessInfo.processInfo.systemUptime) != .needsBroadcast
    // Only query metadata while configuring a service. Read the key at connection time.
    let hasKey = engine.isCloud ? (try? credentials.isPresent(engine.credentialService)) : false
    let missingKey = engine.isCloud && hasKey != true
    let needsDownload = engine == .apple && pairState == .needsDownload
    startButton.isEnabled = !finishing && !downloading && !preparing && (running || startPending || pairState != .checking)
    let primaryTitle: String
    if finishing { primaryTitle = "结束中…" }
    else if downloading { primaryTitle = "准备语言包…" }
    else if preparing { primaryTitle = "准备收音…" }
    else if waiting { primaryTitle = "重新打开广播面板" }
    else if running { primaryTitle = "停止" }
    else if startPending { primaryTitle = "取消连接" }
    else if missingKey { primaryTitle = engine.addKeyTitle }
    else if engine == .apple && !waiting && pairState == .checking { primaryTitle = "检查本地语言…" }
    else if engine == .apple && !waiting && localSources.isEmpty { primaryTitle = "重新检查本地语言" }
    else if engine == .apple && !waiting && !localSources.contains(selection.source) { primaryTitle = "选择可用的声音语言" }
    else if !waiting && localPermission == .denied { primaryTitle = "去设置开启语音识别" }
    else if !waiting && localPermission == .restricted { primaryTitle = "重新检查语音识别权限" }
    else if needsDownload { primaryTitle = "准备本地语言包" }
    else if engine == .apple && !waiting && !pairState.canStart { primaryTitle = "选择可用的字幕语言" }
    else { primaryTitle = "开始听" }
    let offerLocal = missingKey && !busy && !previewing
    localButton.isHidden = !offerLocal
    startButton.configuration?.titleTextAttributesTransformer = offerLocal ? Self.choiceTitle : Self.primaryTitleFont
    startButton.configuration?.contentInsets = offerLocal ? .init(top: 14, leading: 4, bottom: 14, trailing: 4) : .init(top: 18, leading: 24, bottom: 18, trailing: 24)
    startButton.configuration?.baseBackgroundColor = running && !waiting ? OsuTheme.stop : (offerLocal ? OsuTheme.soft : OsuTheme.accent)
    startButton.configuration?.baseForegroundColor = running && !waiting ? .white : (offerLocal ? OsuTheme.accent : OsuTheme.onAccent)
    startButton.configuration?.title = primaryTitle
    startButton.configuration?.showsActivityIndicator = finishing || downloading || preparing || startPending
    let accessory = localPermission == .denied && !busy && localSources.contains(selection.source) ? "gearshape" :
      (engine == .apple && !localSources.contains(selection.source) ? "globe" : "waveform")
    startButton.configuration?.image = offerLocal ? nil : UIImage(systemName: running && !waiting || startPending ? "stop.fill" : accessory)
    secondaryButton.isHidden = !waiting && !finishing
    secondaryButton.configuration?.title = finishing ? "立即结束" : "取消"
    if finishing { phaseTitle.text = "正在收尾" }
    else if waiting { phaseTitle.text = "等待广播" }
    else if testingSample { phaseTitle.text = "测试中" }
    else if running {
      switch lastCaptureState {
      case .waitingForAudio: phaseTitle.text = "等待声音"
      case .silent: phaseTitle.text = "收到静音"
      case .paused: phaseTitle.text = "广播暂停"
      default: phaseTitle.text = "正在听"
      }
    } else { phaseTitle.text = previewing ? "离线示例" : "未收音" }
    // The transcription-only mode must not overwrite the bilingual preference.
    originalSwitch.isOn = originalOnly || picture.showsOriginal
    originalButton.isEnabled = !originalOnly
    originalButton.configuration?.title = originalOnly ? "仅原文" : "显示原文"
    originalButton.configuration?.image = UIImage(systemName: originalSwitch.isOn ? "checkmark.circle.fill" : "circle")
    originalButton.accessibilityLabel = originalOnly ? "仅原文" : "显示原文"
    originalButton.accessibilityValue = originalSwitch.isOn ? "已开启" : "已关闭"
    sourceButton.configuration?.title = selection.source == "auto" ? "自动识别" : LanguageSelection.display(selection.source)
    sourceButton.configuration?.subtitle = "声音"
    targetButton.configuration?.title = LanguageSelection.subtitleTitle(selection.target)
    targetButton.configuration?.subtitle = "字幕"
    pipButton.isHidden = !running || testingSample || finishing || !mediaActive || picture.active
    if previewing { serviceHint.text = "轻点暂停或继续，左右滑动换句\n离线示例 · 不收音，不上传，不计费" }
    else if finishing { serviceHint.text = "收音已停止，正在等待最后一句" }
    else if waiting {
      let privacy = engine.isCloud ? "音频将上传至 \(engine.recipient) · 按用量计费" : "音频留在设备上"
      serviceHint.text = "请选择 Osu Audio 并点「开始广播」\n" + privacy
    }
    else if capture.connected {
      let privacy = engine.isCloud ? "音频上传至 \(engine.recipient) · 按用量计费" : "音频留在设备上"
      serviceHint.text = privacy + "\n关闭小窗不会停止收音，请点「停止」"
    }
    else if engine.isCloud {
      let local = offerLocal ? "Apple 本地不上传\n" : ""
      serviceHint.text = local + "云端收音后上传至 \(engine.recipient) · 按用量计费" + (pairState.canStart ? "" : "\n请将声音设为自动识别，或选择不同的字幕语言。")
    }
    else if pairState == .checking { serviceHint.text = "Apple 本地 · 正在检查语言资源" }
    else if localSources.isEmpty { serviceHint.text = "本机暂无可用的识别语言。可先播放离线示例，稍后重试。" }
    else if !localSources.contains(selection.source) { serviceHint.text = "本机暂不支持所选声音语言，不会上传音频" }
    else if localPermission == .denied { serviceHint.text = "语音识别未获允许，尚未收音" }
    else if localPermission == .restricted { serviceHint.text = "系统限制了语音识别。解除限制后可重试，或先播放示例。" }
    else { serviceHint.text = pairState.canStart ? "Apple 本地 · 音频留在设备上" : pairState.message }
    if engine.isCloud {
      keyButton.configuration?.title = engine.credentialTitle
      keyButton.configuration?.subtitle = hasKey == nil ? "系统钥匙串暂不可用" : (missingKey ? "尚未添加" : "已保存 · 可更换或移除")
      languageStatus.text = "\(engine.model)\n开始广播后，音频将发送到 \(engine.recipient)，由你的账户按用量计费。"
      return
    }
    languageStatus.text = (localSources.contains(selection.source) ? "已检测到此语言的本地识别能力。\n" : "所选语言的本地识别当前不可用。可换语言或稍后重新检查；识别资源由系统提供，应用内无法直接下载，也不会改用云端识别。\n") + pairState.message
  }
  @objc private func refreshPressed() { guard !running && !startPending && !downloading else { return }; refreshLanguages() }
  private func choose(_ value: LanguageSelection) {
    guard !running && !startPending && !downloading else { return }
    stopExample()
    selection = engine == .apple ? value.localSelection : value; translator = nil
    let prefix = engine.languagePrefix
    UserDefaults.standard.set(selection.source, forKey: prefix + "source"); UserDefaults.standard.set(selection.target, forKey: prefix + "target")
    if engine == .apple && !value.target.isEmpty && selection.target.isEmpty { setStatus("声音和字幕语言相同，已切为只显示原文。") }
    refreshLanguages()
    revealLanguagePair()
  }
  private func revealLanguagePair() {
    // A longer language name can turn the pair into two rows on a small screen.
    view.layoutIfNeeded()
    if let scroll = languageRow.superview?.superview as? UIScrollView {
      let rect = languageRow.convert(languageRow.bounds, to: scroll)
      scroll.scrollRectToVisible(rect.insetBy(dx: 0, dy: -6), animated: true)
    }
  }
  @objc private func pickLanguage(_ sender: UIButton) {
    guard !running, !startPending, !downloading, presentedViewController == nil else { return }
    let source = sender === sourceButton
    let selectedEngine = engine
    let picker = LanguagePicker(title: source ? "声音语言" : "字幕语言", choices: source ? sourceChoices : targetChoices,
                                selected: source ? selection.source : selection.target) { [weak self] id in
      guard let self, self.engine == selectedEngine else { return }
      let options = source ? self.sourceChoices : self.targetChoices
      guard options.contains(where: { $0.id == id && $0.enabled }) else { return }
      self.choose(.init(source: source ? id : self.selection.source, target: source ? self.selection.target : id))
    }
    let sheet = UINavigationController(rootViewController: picker)
    sheet.modalPresentationStyle = .pageSheet
    sheet.sheetPresentationController?.detents = [.large()]
    sheet.sheetPresentationController?.prefersGrabberVisible = true
    present(sheet, animated: true)
  }
  private func refreshLanguages() {
    example.configure(selection, idle: hasSession ? nil : picture)
    catalogRevision += 1; let revision = catalogRevision; let captured = selection
    catalogTask?.cancel(); pairState = .checking
    if engine.isCloud {
      localSources = []
      sourceChoices = engine.sources.map { ($0, $0 == "auto" ? "自动识别" : LanguageSelection.display($0), $0 != selection.target) }
      targetChoices = engine.targets.map { ($0, LanguageSelection.subtitleTitle($0), $0 != selection.source) }
      pairState = engine.valid(source: selection.source, target: selection.target) ? .installed : .unsupported
      updateControls(); log.record("language", "\(engine.rawValue)_selected", source: selection.source, target: selection.target); return
    }
    let locales = SFSpeechRecognizer.supportedLocales().sorted { LanguageSelection.display($0.identifier) < LanguageSelection.display($1.identifier) }
    localSources = Set(locales.filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }.map(\.identifier))
    sourceChoices = locales.map { locale in
      let available = localSources.contains(locale.identifier)
      return (locale.identifier, LanguageSelection.display(locale.identifier) + (available ? "" : " · 本地不可用"), available)
    }
    sourceChoices.sort { $0.enabled && !$1.enabled }
    targetChoices = [("", "仅显示原文", true)]
    if captured.target.isEmpty { pairState = .transcriptionOnly }
    updateControls()
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
      guard let self, self.catalogRevision == revision, self.pairState == .checking else { return }
      self.catalogRevision += 1; self.catalogTask?.cancel(); self.pairState = .checkFailed; self.updateControls(); self.log.record("language", "check_timeout")
    }
    catalogTask = Task { [weak self] in
      let availability = LanguageAvailability()
      let languages = await availability.supportedLanguages
      let state: PairReadiness
      if captured.target.isEmpty { state = .transcriptionOnly }
      else if #available(iOS 26.0, *) {
        switch await availability.status(from: captured.sourceLanguage, to: captured.targetLanguage) {
        case .installed: state = .installed
        case .supported: state = .needsDownload
        case .unsupported: state = .unsupported
        @unknown default: state = .unsupported
        }
      } else { state = .requiresNewerOS }
      guard let self, !Task.isCancelled, self.catalogRevision == revision, self.selection == captured else { return }
      if #available(iOS 26.0, *) {
        let identifiers = Set(languages.map { LanguageSelection.identifier($0) })
        self.targetChoices = [("", "仅显示原文", true)] + identifiers.sorted {
          LanguageSelection.display($0) < LanguageSelection.display($1)
        }.map { ($0, LanguageSelection.display($0), $0 != LanguageSelection.identifier(captured.sourceLanguage)) }
      }
      self.pairState = state; self.updateControls()
      self.log.record("language", state.rawValue, source: captured.source, target: captured.target.isEmpty ? "none" : captured.target)
    }
  }
  @objc private func prepareLanguages() {
    guard !running && !startPending && !downloading, pairState == .needsDownload || pairState == .installed else { return }
    downloading = true; updateControls(); let captured = selection
    log.record("translation", "download_requested", source: captured.source, target: captured.target)
    let sheet = UIHostingController(rootView: LanguageDownloadView(selection: captured) { [weak self] ok in
      DispatchQueue.main.async {
        guard let self, self.downloading else { return }
        self.downloading = false; self.presenter.dismiss(animated: true); self.log.record("translation", ok ? "download_ready" : "download_cancelled")
        self.refreshLanguages()
      }
    })
    sheet.isModalInPresentation = true; present(sheet, animated: true)
  }
  @objc private func startPressed() {
    if running { showPicture(); return }
    guard !startPending && !downloading else { return }
    guard requestBroadcast != nil || broadcastPicker.isAvailable else {
      setStatus("找不到 Osu Audio。请保留并签名广播扩展，再重新安装。")
      return
    }
    if engine.isCloud && !pairState.canStart { setStatus("声音和字幕语言相同，请在上方选择不同的语言。"); return }
    if engine.isCloud { startCloud(); return }
    guard pairState.canStart && localSources.contains(selection.source) else { setStatus("此语言暂不可用，请选择其他语言或在设置中检查资源。"); openSettings(); return }
    startPending = true; generation += 1; let epoch = generation; updateControls()
    log.begin(source: selection.source, target: selection.target.isEmpty ? "none" : selection.target)
    log.snapshot(running: false, pip: false, metrics: [:])
    SFSpeechRecognizer.requestAuthorization { [weak self] permission in
      DispatchQueue.main.async {
        guard let self, self.startPending, self.generation == epoch else { return }
        self.log.record("permission", "speech", metrics: ["permission": Double(permission.rawValue)])
        guard permission == .authorized else { self.startPending = false; self.updateControls(); self.setStatus(self.idleMessage); self.log.record("session", "permission_denied"); return }
        self.startSession()
      }
    }
  }
  private func bindReceiver() {
    let epoch = generation
    let delivery = PCMDeliveryBuffer(); audioDelivery?.cancel(); audioDelivery = delivery
    receiver.onEvent = { [weak self] event, error, metrics in
      DispatchQueue.main.async {
        guard let self, self.running, !self.finishing, self.generation == epoch else { return }
        if event != "heartbeat" { self.log.record("transport", event, metrics: metrics, error: error) }
        let now = ProcessInfo.processInfo.systemUptime
        switch event {
        case "ready": self.capture.receiverReady(); self.updateCaptureStatus(); self.openBroadcastPicker()
        case "connecting": self.capture.connectionStarted()
        case "connected":
          self.capture.connectionReady(at: now); self.updateCaptureStatus()
          if self.engine.isCloud { self.connectCloud() }
          else { self.startRecognition() }
          guard self.running else { return }
          self.broadcastRequested = false; self.activateCapturedMedia()
        case "heartbeat", "started": self.capture.heartbeat(at: now)
        case "paused": self.capture.setPaused(true, at: now)
        case "resumed": self.capture.setPaused(false, at: now)
        case "ended": self.capture.stop(); self.updateCaptureStatus(); self.finishSession(reason: "broadcast_ended")
        case "failed", "listener_failed", "authentication_timeout": self.stopSession(reason: event); self.setStatus("收音连接已中断，请重新开始。"); return
        default: break
        }
        if self.running && !self.finishing { self.updateCaptureStatus() }
      }
    }
    receiver.onAudio = { [weak self] data in
      switch delivery.append(data) {
      case .buffered, .closed: break
      case .overflow:
        DispatchQueue.main.async { [weak self] in
          guard let self, self.generation == epoch else { return }
          self.log.record("audio", "delivery_overflow"); self.stopSession(reason: "audio_overflow"); self.setStatus("音频处理跟不上播放速度，已停止收音。请重新开始。")
        }
      case .schedule:
        DispatchQueue.main.async { [weak self] in
          guard let self, self.generation == epoch else { delivery.cancel(); return }
          while let data = delivery.next() { self.consume(data) }
        }
      }
    }
  }
  private func updateCaptureStatus() {
    guard !testingSample else { return }
    let state = capture.state(at: ProcessInfo.processInfo.systemUptime)
    guard state != lastCaptureState else { return }
    lastCaptureState = state; log.record("capture", state.rawValue); setStatus(state.message); updateControls()
    if state == .lost { stopSession(reason: "broadcast_lost"); setStatus(state.message) }
  }
  private func activateCapturedMedia() {
    guard running, !finishing, !testingSample, capture.connected, !mediaActive else { return }
    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
      try AVAudioSession.sharedInstance().setActive(true); mediaActive = true
    } catch { log.record("audio", "start_failed", error: error); stopSession(reason: "media_failed"); setStatus("无法开启字幕小窗，收音已停止。可重新开始。"); return }
    log.record("media", "activated_after_broadcast")
    if engine == .apple && request == nil { startRecognition() }
    picture.start(); updateControls()
  }
  private func beginCaptureHandoff() {
    guard captureHandoffTask == .invalid else { return }
    let epoch = generation
    captureHandoffTask = backgroundTasks.begin("Connect Osu Audio") { [weak self] in
      guard let self, self.generation == epoch, self.captureHandoffTask != .invalid, !self.finishing else { return }
      self.endCaptureHandoff()
      guard self.running, !self.testingSample else { return }
      self.log.record("capture", "handoff_expired")
      if self.capture.connected {
        self.stopSession(reason: "picture_handoff_expired"); self.setStatus("字幕小窗未能开启，收音已停止。请回到 Osu 重新开始。")
      } else {
        self.stopSession(reason: "broadcast_wait_expired"); self.setStatus("等待广播已超时，未开始收音。请点「开始听」重试。")
      }
    }
  }
  private func endCaptureHandoff() {
    guard captureHandoffTask != .invalid else { return }
    let task = captureHandoffTask; captureHandoffTask = .invalid
    backgroundTasks.end(task)
  }
  private func startSession() {
    startPending = false
    if engine == .apple {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: selection.source)), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
      log.record("speech", "local_unavailable"); setStatus("所选语言的本地识别暂不可用，请换语言或稍后重新检查。"); updateControls(); return
    }
    self.recognizer = recognizer
    translator = nil
    if !selection.target.isEmpty {
      guard #available(iOS 26.0, *), pairState == .installed else { updateControls(); return }
      translator = TranslationSession(installedSource: selection.sourceLanguage, target: selection.targetLanguage)
    }
    }
    cloudRetryWork?.cancel(); cloudRetryWork = nil; cloudRecoveryAttempts = 0
    generation += 1; bindReceiver()
    do {
      if !testingSample { try receiver.start() }
    } catch { log.record("transport", "start_failed", error: error); receiver.stop(); cloud?.stop(); cloud = nil; testingSample = false; updateControls(); setStatus("无法准备收音，错误已写入诊断。"); return }
    hasSession = true
    capture.start(); lastCaptureState = .idle; running = true; sourceFinals = 0; translationFinals = 0; cloudBytes = 0; receivedFrames = 0; seconds = 0; peak = 0; recognitionUpdates = 0; translationUpdates = 0; recognitionRestarts = 0; translationMS = 0; appleStream = engine == .apple ? AppleCaptionStream() : nil; translationBusy = false; sessionStarted = Date(); lastAudio = .distantPast; lastJournal = .distantPast
    if !testingSample { broadcastRequested = true; beginCaptureHandoff() }
    transcript.text = "原文等待中"; translation.text = selection.target.isEmpty ? "仅显示原文" : "译文等待中"
    picture.resetLyrics(original: "等待其他 App 的声音", translated: selection.target.isEmpty ? "仅显示原文" : "等待翻译", translationEnabled: !selection.target.isEmpty)
    updateControls(); updateCounts(); updateCaptureStatus()
    heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    log.record("session", "waiting_for_broadcast"); picture.showStill(); writeSnapshot(); if testingSample { beginSample() }
  }
  private func startRecognition() {
    recognitionGeneration += 1; let epoch = recognitionGeneration
    appleStream?.rotate()
    recognition?.cancel(); recognitionRestarts += 1
    let req = SFSpeechAudioBufferRecognitionRequest(); req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = true; req.addsPunctuation = true; req.taskHint = .dictation
    request = req; lastRotation = Date(); log.record("speech", "task_started", metrics: ["recognitionRestarts": Double(recognitionRestarts)])
    recognition = recognizer?.recognitionTask(with: req) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.running, self.recognitionGeneration == epoch else { return }
        if let result {
          self.acceptAppleTranscript(result.bestTranscription.formattedString, final: result.isFinal)
          if self.recognitionUpdates == 1 { self.log.record("speech", "first_result") }
        }
        if let error { self.log.record("speech", "task_failed", error: error); self.setStatus("识别暂时中断，正在重试；错误代码已写入诊断。") }
        if error != nil || result?.isFinal == true {
          self.request = nil
          DispatchQueue.main.asyncAfter(deadline: .now() + (error == nil ? 1 : 3)) {
            guard self.running, self.recognitionGeneration == epoch else { return }; self.startRecognition()
          }
        }
      }
    }
  }
  private func acceptAppleTranscript(_ text: String, final: Bool) {
    guard let stream = appleStream else { return }
    let changes = stream.receive(text, final: final)
    guard let latest = changes.last else { return }
    recognitionUpdates += 1; transcript.text = latest.source
    sourceFinals += changes.filter(\.final).count
    if translator == nil {
      for change in changes { showAppleLines(stream.lines(change)) }
    } else {
      stream.enqueue(changes)
      if recognitionUpdates == 1 || stream.pending.first?.final == true { translateNextAppleSegment() }
    }
  }

  private func showAppleLines(_ lines: [MimiCaptionCore.Line]) {
    for line in lines {
      if let original = line.source { picture.updateOriginal(original, id: line.id, final: line.final) }
      if let target = line.translation { picture.updateTranslation(target, id: line.id, final: line.final) }
    }
  }

  private func translateNextAppleSegment() {
    guard running, !finishing, !translationBusy, let translator, let stream = appleStream,
          let segment = stream.take() else { return }
    let epoch = generation, began = Date()
    translationBusy = true
    translationWork = Task { [weak self] in
      do {
        let result = try await translator.translate(segment.source)
        guard let self, self.running, self.generation == epoch, !Task.isCancelled else { return }
        self.translationBusy = false
        // Pair against the submitted snapshot, never a later partial transcript.
        self.showAppleLines(stream.lines(segment, translation: result.targetText))
        self.translation.text = result.targetText
        self.translationUpdates += 1
        if segment.final { self.translationFinals += 1 }
        self.translationMS = Date().timeIntervalSince(began) * 1000
        if self.translationUpdates == 1 { self.log.record("translation", "first_result", metrics: ["translationMS": self.translationMS]) }
        if stream.pending.first?.final == true { self.translateNextAppleSegment() }
      } catch {
        guard let self, self.running, self.generation == epoch, !Task.isCancelled else { return }
        self.translationBusy = false; self.translator = nil
        self.log.record("translation", "failed", error: error)
        let latest = stream.latest ?? segment
        self.picture.resetLyrics(original: "", translated: "", translationEnabled: false)
        self.picture.updateOriginal(latest.source, id: String(latest.id), final: latest.final)
        self.setStatus("本地翻译暂不可用，已继续显示原文。请停止后重新检查语言包。")
      }
    }
  }
  private func consume(_ data: Data) {
    guard running && !finishing else { return }
    if receivedFrames == 0 { log.record("audio", "first_frame") }
    receivedFrames += 1; seconds += Double(data.count) / 32000; lastAudio = Date()
    peak = data.withUnsafeBytes { bytes in
      stride(from: 0, to: data.count, by: 2).reduce(0.0) { max($0, abs(Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $1, as: Int16.self)))) / 32768) }
    }
    capture.audio(peak: peak, at: ProcessInfo.processInfo.systemUptime); updateCaptureStatus()
    if engine.isCloud { cloud?.append(data) }
    else if let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true), let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / 2)), let dest = pcm.int16ChannelData?[0] {
      pcm.frameLength = pcm.frameCapacity; data.copyBytes(to: UnsafeMutableRawBufferPointer(start: dest, count: data.count)); request?.append(pcm)
    }
  }
  private var metrics: [String: Double] {
    ["sourceFinals": Double(sourceFinals), "translationFinals": Double(translationFinals), "cloudBytes": Double(cloudBytes), "audioFrames": Double(receivedFrames), "audioSeconds": seconds, "recognitionUpdates": Double(recognitionUpdates), "translationUpdates": Double(translationUpdates), "peak": peak, "elapsed": Date().timeIntervalSince(sessionStarted), "translationMS": translationMS, "recognitionRestarts": Double(recognitionRestarts), "audioGapSeconds": receivedFrames == 0 ? Date().timeIntervalSince(sessionStarted) : Date().timeIntervalSince(lastAudio)].merging(picture.metrics) { _, new in new }
  }
  private func writeSnapshot() { log.snapshot(running: running && !finishing, pip: running && !finishing && picture.active, metrics: metrics, captureState: finishing ? "finishing" : (testingSample ? "sample" : capture.state(at: ProcessInfo.processInfo.systemUptime).rawValue)) }
  private func updateCounts() {
    let caption = running ? "当前会话" : "上次会话"
    counts.text = receivedFrames == 0 ? "尚未收到音频" : caption + String(format: " · 音频 %.1f 秒\n识别 %d 次 · 翻译 %d 次", seconds, recognitionUpdates, translationUpdates)
  }
  private func tick() {
    guard running else { return }
    updateCounts()
    if !testingSample && !finishing { updateCaptureStatus() }
    guard running else { return }
    if engine == .apple && mediaActive && !finishing && Date().timeIntervalSince(lastRotation) > 45 { startRecognition() }
    if engine == .apple { translateNextAppleSegment() }
    if Date().timeIntervalSince(lastJournal) >= 5 { log.record("session", "counters", metrics: metrics); lastJournal = Date() }
    writeSnapshot()
  }
  private func showDiagnosticFeedback(_ message: String) {
    diagnosticFeedback.text = message; diagnosticFeedback.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message)
  }
  @objc private func copyDiagnostics() {
    UIPasteboard.general.string = log.report()
    copyDiagnosticsButton.configuration?.title = "已复制诊断"
    showDiagnosticFeedback("诊断已复制，可粘贴到反馈消息中。内容不含音频、字幕或密钥。")
  }
  @objc private func exportDiagnostics() {
    do {
      let url = try log.export(); let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      let source = presenter.view!
      sheet.popoverPresentationController?.sourceView = source; sheet.popoverPresentationController?.sourceRect = CGRect(x: source.bounds.midX, y: source.bounds.midY, width: 1, height: 1)
      presenter.present(sheet, animated: true)
    } catch { showDiagnosticFeedback("无法导出诊断，请检查设备存储空间。") }
  }
  @objc private func stopPressed() {
    if finishing { stopSession(reason: "finish_cancelled") }
    else { finishSession(reason: "user_stopped") }
  }
  private func finishSession(reason: String) {
    // A repeated PiP/transport callback must not cancel an in-flight final result.
    guard !finishing else { return }
    guard running && (capture.connected || testingSample || reason == "broadcast_ended") && engine.isCloud, let client = cloud else { stopSession(reason: reason); return }
    let epoch = generation, sample = testingSample
    finishing = true
    // Keep execution until the client's bounded finish completes. Acquire before
    // releasing PiP/audio: a background app can otherwise suspend in this gap.
    finishBackgroundTask = backgroundTasks.begin("Finish Osu subtitles") { [weak self] in
      guard let self, self.finishing, self.generation == epoch else { return }
      self.log.record("cloud", "finish_background_expired")
      self.stopSession(reason: reason)
      self.setStatus("已停止，部分末句可能未返回。")
    }
    guard finishBackgroundTask != .invalid else {
      log.record("cloud", "finish_background_unavailable"); stopSession(reason: reason)
      setStatus("已停止，部分末句可能未返回。")
      return
    }
    endCaptureHandoff()
    receiver.stop(); audioDelivery?.cancel(); capture.stop(); sampleTest.cancel(); sampleTimer?.invalidate(); sampleTimer = nil; sampleData.removeAll()
    // Persist the stopped capture even if the system later terminates the app.
    writeSnapshot(); picture.stop()
    if mediaActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); mediaActive = false }
    setStatus("已停止收音，正在收好最后一句…"); updateControls(); log.record("cloud", "finishing")
    client.finish { [weak self, weak client] confirmed in
      guard let self, let client, self.cloud === client, self.generation == epoch else { return }
      self.log.record("cloud", confirmed ? "finish_confirmed" : "finish_incomplete", metrics: self.metrics)
      let sampleOK = confirmed && self.sourceFinals > 0 && self.translationFinals > 0
      let completedSample = sample && reason == "sample_complete"
      if sample { self.log.record("cloud", completedSample ? (sampleOK ? "synthetic_sample_passed" : "synthetic_sample_incomplete") : "synthetic_sample_stopped", metrics: self.metrics) }
      self.stopSession(reason: reason)
      if completedSample { self.setStatus(sampleOK ? "测试完成，已收到完整原文和译文。" : "测试结束，末句未完整返回，可重试。") }
      else if !confirmed { self.setStatus("已停止，部分末句可能未返回。") }
      else if self.picture.hasVisibleCaption {
        self.setStatus(reason == "broadcast_ended" ? "广播已停止，最后的字幕留在这里。" : "已结束，最后的字幕留在这里。")
      } else { self.setStatus("已结束，收音已停止。") }
    }
  }
  private func stopSession(reason: String) {
    // Save idle state and close the socket before giving up background execution.
    defer { endFinishBackgroundTask() }
    let cancelledWait = running && !capture.connected && !testingSample && reason == "user_stopped"
    let wasPending = startPending
    cloudRetryWork?.cancel(); cloudRetryWork = nil; cloudRecoveryAttempts = 0
    endCaptureHandoff()
    broadcastRequested = false
    audioDelivery?.cancel(); audioDelivery = nil; capture.stop()
    testingSample = false; finishing = false; sampleTest.cancel(); sampleTimer?.invalidate(); sampleTimer = nil; sampleData.removeAll()
    generation += 1; startPending = false; cloud?.stop(); cloud = nil
    guard running else { if wasPending { log.record("session", reason); log.snapshot(running: false, pip: false, metrics: [:]); setStatus("已取消连接。") }; picture.stop(); updateControls(); return }
    running = false; recognitionGeneration += 1
    heartbeat?.invalidate(); heartbeat = nil; receiver.stop(); request?.endAudio(); request = nil; recognition?.cancel(); recognition = nil
    translationWork?.cancel(); translationWork = nil; translationBusy = false; appleStream = nil
    if #available(iOS 26.0, *) { translator?.cancel() }; translator = nil
    picture.stop()
    picture.finishPreview()
    if mediaActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); mediaActive = false }
    log.record("session", reason, metrics: metrics); writeSnapshot(); updateControls(); updateCounts()
    setStatus(cancelledWait ? "已取消，未开始收音。" : "已停止。准备好了就再开始。")
    refreshLanguages()
    if cancelledWait { revealLanguagePair() }
  }
  private func endFinishBackgroundTask() {
    guard finishBackgroundTask != .invalid else { return }
    let task = finishBackgroundTask; finishBackgroundTask = .invalid
    backgroundTasks.end(task)
  }
  private func setStatus(_ text: String) { statusBeforePreview = text; if !example.playing { status.text = text } }
}
