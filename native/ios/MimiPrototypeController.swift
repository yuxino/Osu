import UIKit
import AVFoundation
import ReplayKit
import Speech
import SwiftUI
import Translation

private struct LanguageDownloadView: View {
  let selection: LanguageSelection
  var done: (Bool) -> Void
  @State private var message = L10n.text("downloadNotice")
  var body: some View {
    ScrollView {
      VStack(spacing: 24) {
        Text(L10n.text("prepareTranslation")).font(.title2.bold())
        Text(LanguageSelection.pair(LanguageSelection.display(selection.source), LanguageSelection.display(selection.target)))
        Text(message).multilineTextAlignment(.center)
        Button(L10n.text("close")) { done(false) }
      }.padding(32)
    }
    .environment(\.layoutDirection, L10n.rtl ? .rightToLeft : .leftToRight)
    .environment(\.locale, L10n.locale)
    .translationTask(source: selection.sourceLanguage, target: selection.targetLanguage) { session in
      do { try await session.prepareTranslation(); guard !Task.isCancelled else { return }; done(true) }
      catch {
        DiagnosticStore.shared.record("translation", "download_failed", error: error)
        message = L10n.text("prepareFailed")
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
    case "": return L10n.text("originalOnly")
    case "zh": return L10n.text("simplifiedChinese")
    case "zh_tw": return L10n.text("traditionalChinese")
    default: return display(id)
    }
  }
}

final class MimiPrototypeController: UIViewController {
  private var engine: SubtitleEngine = .alibaba
  private static let engines: [SubtitleEngine] = [.alibaba, .apple, .openAI, .gemini]
  private let engineSwitch = UISegmentedControl(items: MimiPrototypeController.engines.map(\.displayName))
  private let typeIcon = UIImageView()
  private let captionSizes = UISegmentedControl(items: CaptionSize.allCases.map(\.title))
  private let example = CaptionExample()
  private lazy var transport = ExampleTransport(sample: example)
  private var sourceChoices: [LanguagePicker.Choice] = []
  private weak var appleTargetPicker: LanguagePicker?
  private var targetChoices: [LanguagePicker.Choice] = [] {
    didSet {
      if engine == .apple { appleTargetPicker?.replaceChoices(targetChoices) }
    }
  }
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
  private weak var settingsContent: UIView?
  private let serviceTitle = UILabel()
  private let sizeRow = UIStackView()
  private let serviceRow = UIStackView()
  private let sizeControls = UIStackView()
  private var sizeWidth: NSLayoutConstraint!
  private var settingsButton: UIButton!
  private let testNotice = UILabel()
  private let serviceMenu = UIButton(type: .system)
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
    picture.onStatus = { [weak self] key in
      guard let self, self.capture.connected else { return }
      let state = self.lastCaptureState
      self.showNotice {
        switch state {
        case .waitingForAudio, .silent, .paused: return state.message + "\n" + L10n.text(key)
        default: return L10n.text(key)
        }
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
            if self.mediaActive { self.showNotice { L10n.text("interruption") } }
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
            } catch { self.stopSession(reason: "receiver_resume_failed"); self.showNotice { L10n.text("resumeFailed") } }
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
  private func button(_ title: String, _ action: Selector) -> UIButton {
    OsuUI.button(title, target: self, action: action)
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
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: OsuUI.gutter),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -OsuUI.gutter)
    ])
    return stack
  }
  private func buildHome() {
    OsuUI.localize(view)
    view.backgroundColor = OsuTheme.background; view.tintColor = OsuTheme.accent
    let header = UIStackView(); header.axis = .horizontal; header.alignment = .center; header.spacing = 8
    header.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(header)
    let character = UIImageView(image: LyricsPainter.character); character.contentMode = .scaleAspectFit; character.isAccessibilityElement = false
    character.widthAnchor.constraint(equalToConstant: 42).isActive = true; character.heightAnchor.constraint(equalToConstant: 42).isActive = true; header.addArrangedSubview(character)
    let title = OsuUI.label("Osu", size: 32, weight: .semibold)
    // The wordmark is artwork; leave room for enlarged functional text below it.
    let brandFont = UIFont.systemFont(ofSize: 32, weight: .semibold)
    title.font = brandFont.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 32) } ?? brandFont
    title.adjustsFontForContentSizeCategory = false
    title.textColor = OsuTheme.ink
    header.addArrangedSubview(title)
    phaseTitle.font = .systemFont(ofSize: 13, weight: .medium)
    phaseTitle.textColor = OsuTheme.muted
    phaseTitle.numberOfLines = 0
    phaseTitle.accessibilityIdentifier = "home.phase"
    phaseTitle.accessibilityTraits.insert(.updatesFrequently)
    header.addArrangedSubview(phaseTitle)
    let settings = button("", #selector(openSettings)); settingsButton = settings; settings.configurationUpdateHandler = nil; settings.configuration = .tinted(); settings.configuration?.cornerStyle = .capsule; settings.configuration?.image = UIImage(systemName: "slider.horizontal.3"); settings.tintColor = OsuTheme.accent; settings.accessibilityLabel = L10n.text("settings"); settings.accessibilityIdentifier = "home.settings"
    settings.contentHorizontalAlignment = .center
    settings.configuration?.contentInsets = .zero; settings.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 20, weight: .regular)
    settings.widthAnchor.constraint(equalToConstant: 46).isActive = true; header.addArrangedSubview(settings)
    NSLayoutConstraint.activate([header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12), header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: OsuUI.gutter), header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -OsuUI.gutter)])

    let footer = UIStackView(); footer.axis = .vertical; footer.spacing = 8; footer.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(footer)
    startButton = button(L10n.text("start"), #selector(primaryPressed))
    var primary = UIButton.Configuration.filled()
    primary.titleLineBreakMode = .byWordWrapping; primary.subtitleLineBreakMode = .byWordWrapping
    primary.titleAlignment = .center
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
    local.title = L10n.text("appleLocal")
    local.subtitle = L10n.text("localNoKey")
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
    localButton.accessibilityHint = L10n.text("localHint")
    localButton.addTarget(self, action: #selector(chooseLocal), for: .touchUpInside)
    primaryRow.insertArrangedSubview(localButton, at: 0)
    primaryRow.spacing = 10
    primaryRow.distribution = .fillEqually
    footer.addArrangedSubview(primaryRow)
    secondaryButton = button(L10n.text("cancel"), #selector(stopPressed)); secondaryButton.configuration = .plain(); secondaryButton.contentHorizontalAlignment = .center; secondaryButton.tintColor = .label; secondaryButton.accessibilityIdentifier = "home.secondary"; footer.addArrangedSubview(secondaryButton)
    serviceHint.numberOfLines = 0; serviceHint.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12), maximumPointSize: 17); serviceHint.textColor = OsuTheme.muted; serviceHint.textAlignment = .center; footer.addArrangedSubview(serviceHint)
    footer.isLayoutMarginsRelativeArrangement = true; footer.directionalLayoutMargins.top = 10
    footer.setContentCompressionResistancePriority(.required, for: .vertical)
    NSLayoutConstraint.activate([footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12), footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: OsuUI.gutter), footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -OsuUI.gutter)])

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
    exampleButton.accessibilityHint = L10n.text("demoHint")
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
    captionSizes.accessibilityLabel = L10n.text("captionSize")
    typeIcon.image = UIImage(systemName: "textformat.size", withConfiguration: UIImage.Configuration(locale: L10n.locale))
    captionSizes.addTarget(self, action: #selector(sizeChanged), for: .valueChanged)
    typeIcon.tintColor = OsuTheme.muted
    typeIcon.contentMode = .scaleAspectFit
    typeIcon.widthAnchor.constraint(equalToConstant: 26).isActive = true
    sizeControls.addArrangedSubview(typeIcon)
    sizeControls.addArrangedSubview(captionSizes)
    sizeControls.spacing = 8; sizeControls.alignment = .center
    sizeRow.addArrangedSubview(originalButton)
    sizeRow.addArrangedSubview(UIView())
    sizeRow.addArrangedSubview(sizeControls)
    sizeRow.alignment = .center; sizeRow.spacing = 8
    sizeWidth = sizeControls.widthAnchor.constraint(equalToConstant: 180)
    sizeWidth.isActive = true
    stack.addArrangedSubview(sizeRow)
    stack.setCustomSpacing(20, after: sizeRow)
    pipButton = button(L10n.text("showPiP"), #selector(showPicture))
    pipButton.configurationUpdateHandler = nil; pipButton.configuration = .tinted()
    pipButton.configuration?.title = L10n.text("showPiP"); pipButton.configuration?.image = UIImage(systemName: "pip.enter")
    pipButton.configuration?.imagePadding = 8; stack.addArrangedSubview(pipButton)
    serviceTitle.text = L10n.text("serviceTitle"); serviceTitle.numberOfLines = 0; serviceTitle.textColor = OsuTheme.ink
    serviceTitle.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 27)
    let titleRow = serviceRow
    titleRow.addArrangedSubview(serviceTitle)
    titleRow.addArrangedSubview(engineDetail)
    titleRow.spacing = 6
    engineDetail.numberOfLines = 0
    engineDetail.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    serviceTitle.setContentCompressionResistancePriority(.init(999), for: .horizontal)
    titleRow.alignment = .center
    engineDetail.font = .systemFont(ofSize: 13, weight: .medium); engineDetail.textColor = OsuTheme.muted
    engineDetail.textAlignment = .natural
    stack.addArrangedSubview(titleRow)
    stack.setCustomSpacing(10, after: titleRow)
    engineSwitch.apportionsSegmentWidthsByContent = true
    engineSwitch.accessibilityIdentifier = "home.engine"; engineSwitch.accessibilityLabel = L10n.text("serviceTitle")
    engineSwitch.addTarget(self, action: #selector(engineChanged), for: .valueChanged)
    for segment in [engineSwitch, captionSizes] {
      segment.selectedSegmentTintColor = OsuTheme.accent
      segment.backgroundColor = OsuTheme.line.withAlphaComponent(0.62)
      segment.setTitleTextAttributes([.foregroundColor: OsuTheme.onAccent, .font: UIFont.systemFont(ofSize: 14, weight: .semibold)], for: .selected)
      segment.setTitleTextAttributes([.foregroundColor: OsuTheme.ink, .font: UIFont.systemFont(ofSize: 14, weight: .medium)], for: .normal)
      segment.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    stack.addArrangedSubview(engineSwitch)
    OsuUI.configureChoice(serviceMenu)
    serviceMenu.accessibilityIdentifier = "home.serviceMenu"
    serviceMenu.showsMenuAsPrimaryAction = true
    serviceMenu.isHidden = true
    stack.addArrangedSubview(serviceMenu)
    OsuUI.configureChoice(sourceButton, language: true); OsuUI.configureChoice(targetButton, language: true)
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
    localRefreshButton = button(L10n.text("recheckLocal"), #selector(refreshPressed))
    originalSwitch.isOn = picture.showsOriginal; originalSwitch.onTintColor = OsuTheme.accent; originalSwitch.accessibilityLabel = L10n.text("showOriginal")
    originalSwitch.addTarget(self, action: #selector(originalVisibilityChanged), for: .valueChanged)
    originalHint.numberOfLines = 0; originalHint.font = UIFont.preferredFont(forTextStyle: .footnote); originalHint.adjustsFontForContentSizeCategory = true; originalHint.textColor = OsuTheme.muted
    languageStatus.numberOfLines = 0; languageStatus.font = UIFont.preferredFont(forTextStyle: .footnote); languageStatus.adjustsFontForContentSizeCategory = true; languageStatus.textColor = OsuTheme.muted
    counts.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); counts.numberOfLines = 0; counts.textColor = .secondaryLabel; counts.text = L10n.text("noAudio")
    sampleButton = button(L10n.text("testJapanese"), #selector(startSampleTest)); longSampleButton = button(L10n.text("testContinuous"), #selector(startLongSampleTest))
    cloudTestSection.accessibilityIdentifier = "settings.paidSample"; cloudTestSection.axis = .vertical; cloudTestSection.spacing = 16
    cloudTestSection.addArrangedSubview(sampleButton); cloudTestSection.addArrangedSubview(longSampleButton)
    testNotice.text = L10n.text("paidTestNotice")
    testNotice.font = .preferredFont(forTextStyle: .footnote)
    testNotice.adjustsFontForContentSizeCategory = true; testNotice.numberOfLines = 0
    cloudTestSection.addArrangedSubview(testNotice)
    diagnosticFeedback.numberOfLines = 0; diagnosticFeedback.font = UIFont.preferredFont(forTextStyle: .footnote); diagnosticFeedback.adjustsFontForContentSizeCategory = true; diagnosticFeedback.textColor = .secondaryLabel; diagnosticFeedback.isHidden = true
    copyDiagnosticsButton = button(L10n.text("copyDiagnostics"), #selector(copyDiagnostics))
    transcript.text = ""; translation.text = ""
  }
  private func previewAction(_ id: String, _ action: Selector) -> UIButton {
    let control = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.titleLineBreakMode = .byWordWrapping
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
    let contentWidth = max(1, view.bounds.width - 2 * OsuUI.gutter)
    let actionFont = UIFont.systemFont(ofSize: fontSize, weight: .medium)
    func measured(_ text: String?, font: UIFont) -> CGFloat {
      ceil(((text ?? "") as NSString).size(withAttributes: [.font: font]).width)
    }
    let actionWidth = min(contentWidth, measured(exampleButton.configuration?.title, font: actionFont) + 55)
    let originalWidth = min(contentWidth, measured(originalButton.configuration?.title, font: actionFont) + 35)
    for (index, width) in previewActionWidths.enumerated() {
      let required = index == 0 ? actionWidth : originalWidth
      if width.constant != required { width.constant = required }
    }
    // A multiline label’s intrinsic width may already reflect its compressed row.
    let stacked = contentWidth < 8 + measured(previewTitle.text, font: previewTitle.font) + actionWidth
    if let sizeWidth {
      let segmentFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
      let widest = CaptionSize.allCases.map { measured($0.title, font: segmentFont) }.max() ?? 0
      let required = max(contentWidth * 0.44, (widest + 18) * 3) + 34
      let vertical = originalWidth + required + 16 > contentWidth
      sizeRow.axis = vertical ? .vertical : .horizontal
      sizeRow.alignment = vertical ? .leading : .center
      sizeRow.arrangedSubviews[1].isHidden = vertical
      sizeWidth.constant = vertical ? contentWidth : required
      let serviceWidth = Self.engines.reduce(CGFloat(0)) { $0 + measured($1.displayName, font: segmentFont) + 23 }
      let menu = L10n.rtl || serviceWidth > contentWidth || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      engineSwitch.isHidden = menu
      serviceMenu.isHidden = !menu
      let wrap = measured(serviceTitle.text, font: serviceTitle.font) + measured(engineDetail.text, font: engineDetail.font) + 12 > contentWidth
      serviceRow.axis = wrap ? .vertical : .horizontal
      serviceRow.alignment = wrap ? .leading : .center
    }
    previewHeading.axis = stacked ? .vertical : .horizontal
    previewHeading.alignment = stacked ? .leading : .center
    // Let a long source borrow space from a short target before stacking.
    let available = contentWidth - languageRow.spacing
    let font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 22)
    func minimum(_ button: UIButton) -> CGFloat {
      let title = (button.configuration?.title ?? "") as NSString
      return max(ceil(title.size(withAttributes: [.font: font]).width), measured(button.configuration?.subtitle, font: .systemFont(ofSize: 15))) + 60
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
      } catch { stopSession(reason: "receiver_retry_failed"); showNotice { L10n.text("prepareAudioFailed") } }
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
    else { showNotice { L10n.text("panelFailed") }; log.record("capture", "system_picker_unavailable") }
  }
  @objc private func pickInterfaceLanguage() {
    guard let page = settingsPage, page.presentedViewController == nil else { return }
    let choices: [LanguagePicker.Choice] = [(L10n.system, L10n.text("followSystem"), true)]
      + L10n.languages.map { ($0.0, $0.1, true) }
    let picker = LanguagePicker(title: L10n.text("interfaceLanguage"), choices: choices,
                                selected: L10n.selection(in: .standard), interface: true) { [weak self, weak page] choice in
      guard let self, let page, choice != L10n.selection(in: .standard) else { return }
      L10n.select(choice)
      self.refreshInterface()
      self.buildSettings(in: page)
      UIAccessibility.post(notification: .screenChanged, argument: nil)
    }
    page.present(OsuUI.sheet(picker), animated: true)
  }

  // Keep the current controller, captured text, service and audio connection alive.
  private func refreshInterface() {
    OsuUI.localize(view)
    settingsButton.accessibilityLabel = L10n.text("settings")
    localButton.configuration?.title = L10n.text("appleLocal")
    localButton.configuration?.subtitle = L10n.text("localNoKey")
    localButton.accessibilityHint = L10n.text("localHint")
    exampleButton.accessibilityHint = L10n.text("demoHint")
    transport.refreshLabels()
    pipButton.configuration?.title = L10n.text("showPiP")
    captionSizes.accessibilityLabel = L10n.text("captionSize")
    typeIcon.image = UIImage(systemName: "textformat.size", withConfiguration: UIImage.Configuration(locale: L10n.locale))
    serviceTitle.text = L10n.text("serviceTitle")
    engineSwitch.accessibilityLabel = serviceTitle.text
    for (index, service) in Self.engines.enumerated() { engineSwitch.setTitle(service.displayName, forSegmentAt: index) }
    for size in CaptionSize.allCases { captionSizes.setTitle(size.title, forSegmentAt: size.rawValue) }
    localRefreshButton.configuration?.title = L10n.text("recheckLocal")
    originalSwitch.accessibilityLabel = L10n.text("showOriginal")
    longSampleButton.configuration?.title = L10n.text("testContinuous")
    testNotice.text = L10n.text("paidTestNotice")
    updateCounts()
    picture.refreshLabels(inSession: running, ended: hasSession && !running && !startPending)
    if let notice { status.text = notice() }
    else { status.text = running ? lastCaptureState.message : idleMessage }
    if running || startPending || downloading { updateControls() }
    else { refreshLanguages() }
    view.setNeedsLayout()
  }

  @objc private func openSettings() {
    guard presentedViewController == nil else { return }
    stopExample()
    let page = UIViewController()
    settingsPage = page
    buildSettings(in: page)
    page.modalPresentationStyle = .pageSheet
    page.sheetPresentationController?.prefersGrabberVisible = true
    present(page, animated: true)
  }
  private func buildSettings(in page: UIViewController) {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    settingsContent?.removeFromSuperview()
    page.view.addSubview(container)
    settingsContent = container
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: page.view.topAnchor),
      container.bottomAnchor.constraint(equalTo: page.view.bottomAnchor),
      container.leadingAnchor.constraint(equalTo: page.view.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: page.view.trailingAnchor)
    ])
    OsuUI.localize(page.view)
    page.view.backgroundColor = OsuTheme.background
    page.view.tintColor = OsuTheme.accent
    let done = button(L10n.text("done"), #selector(closeSettings)); done.setContentHuggingPriority(.required, for: .horizontal); done.setContentCompressionResistancePriority(.required, for: .horizontal)
    var doneStyle = UIButton.Configuration.filled()
    doneStyle.title = L10n.text("done"); doneStyle.baseBackgroundColor = OsuTheme.accent; doneStyle.baseForegroundColor = OsuTheme.onAccent
    doneStyle.cornerStyle = .capsule; doneStyle.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
    done.accessibilityIdentifier = "settings.done"
    done.configurationUpdateHandler = nil; done.configuration = doneStyle
    let title = OsuUI.label(L10n.text("settings"), size: 28, weight: .semibold); title.accessibilityTraits.insert(.header); title.textColor = OsuTheme.ink
    let heading = UIStackView(arrangedSubviews: [title, done]); heading.axis = page.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal; heading.spacing = 10; heading.alignment = heading.axis == .vertical ? .leading : .center; heading.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(heading)
    NSLayoutConstraint.activate([heading.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: OsuUI.gutter), heading.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: OsuUI.gutter), heading.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -OsuUI.gutter)])
    let stack = pageStack(in: container, top: 20, below: heading)
    stack.spacing = 16
    func card(_ color: UIColor = OsuTheme.surface) -> UIStackView {
      let group = OsuUI.card(color)
      stack.addArrangedSubview(group)
      return group
    }
    let interface = button(L10n.text("interfaceLanguage"), #selector(pickInterfaceLanguage))
    interface.configuration?.image = UIImage(systemName: "globe")
    interface.configuration?.imagePlacement = .leading
    interface.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 21, weight: .medium)
    interface.configuration?.subtitle = L10n.selectedName
    interface.accessibilityIdentifier = "settings.interface"
    interface.accessibilityLabel = L10n.text("interfaceLanguage")
    interface.accessibilityValue = L10n.selectedName
    interface.accessibilityHint = L10n.text("interfaceHint")
    stack.addArrangedSubview(interface)
    let service = card(OsuTheme.soft)
    let headingText = OsuUI.label(engine.isCloud ? L10n.text("cloudTitle", engine.displayName) : L10n.text("deviceTitle"), size: 17, weight: .semibold)
    headingText.textColor = OsuTheme.accent; headingText.accessibilityTraits.insert(.header)
    service.addArrangedSubview(headingText)
    let source = selection.source == "auto" ? L10n.text("automatic") : LanguageSelection.display(selection.source)
    let languages = OsuUI.label(LanguageSelection.pair(source, LanguageSelection.subtitleTitle(selection.target)), size: 16, weight: .medium)
    languages.textColor = OsuTheme.ink; service.addArrangedSubview(languages)
    service.addArrangedSubview(languageStatus)
    for action in [keyButton!, localRefreshButton!] {
      action.configurationUpdateHandler = nil
      var style = UIButton.Configuration.filled()
      style.baseForegroundColor = OsuTheme.accent; style.baseBackgroundColor = OsuTheme.surface
      style.title = action.configuration?.title; style.subtitle = action.configuration?.subtitle
      style.titleLineBreakMode = .byWordWrapping; style.subtitleLineBreakMode = .byWordWrapping
      style.titleAlignment = .leading; style.titlePadding = 4; style.cornerStyle = .large
      style.contentInsets = .init(top: 14, leading: 14, bottom: 14, trailing: 14)
      style.image = UIImage(systemName: action === keyButton ? "key" : "arrow.clockwise")
      style.imagePadding = 10; style.preferredSymbolConfigurationForImage = .init(pointSize: 16, weight: .medium)
      action.configuration = style; action.contentHorizontalAlignment = .leading
      service.addArrangedSubview(action)
    }
    let subtitles = card()
    let originalTitle = OsuUI.label(L10n.text("showOriginal"), size: 17, weight: .medium); originalTitle.textColor = OsuTheme.ink
    originalTitle.isAccessibilityElement = false
    let originalRow = UIStackView(arrangedSubviews: [originalTitle, originalSwitch]); originalRow.alignment = .center; originalRow.spacing = 16
    originalSwitch.setContentHuggingPriority(.required, for: .horizontal); originalSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
    subtitles.addArrangedSubview(originalRow); subtitles.addArrangedSubview(originalHint)
    let usage = OsuUI.label(L10n.text("usage"), size: 15)
    usage.textColor = OsuTheme.muted
    let more = card()
    addDisclosure(L10n.text("usageTitle"), content: usage, to: more)
    let diagnostics = UIStackView(); diagnostics.axis = .vertical; diagnostics.spacing = 16
    diagnostics.addArrangedSubview(cloudTestSection)
    copyDiagnosticsButton.configuration?.title = L10n.text("copyDiagnostics")
    diagnostics.addArrangedSubview(counts); diagnostics.addArrangedSubview(copyDiagnosticsButton); diagnostics.addArrangedSubview(button(L10n.text("exportDiagnostics"), #selector(exportDiagnostics)))
    diagnosticFeedback.text = nil; diagnosticFeedback.isHidden = true; diagnostics.addArrangedSubview(diagnosticFeedback)
    let privacy = OsuUI.label(L10n.text("diagnosticPrivacy"), size: 12); privacy.textColor = .secondaryLabel; diagnostics.addArrangedSubview(privacy)
    #if targetEnvironment(simulator)
    diagnostics.addArrangedSubview(OsuUI.label(L10n.text("simulatorNotice"), size: 12))
    #endif
    addDisclosure(L10n.text("diagnostics"), content: diagnostics, to: more)
    updateControls()
  }
  private func addDisclosure(_ title: String, content: UIView, to stack: UIStackView) {
    if !stack.arrangedSubviews.isEmpty {
      let divider = UIView(); divider.backgroundColor = OsuTheme.line
      divider.heightAnchor.constraint(equalToConstant: 1).isActive = true; stack.addArrangedSubview(divider)
    }
    let toggle = UIButton(type: .system)
    var config = UIButton.Configuration.plain(); config.title = title; config.baseForegroundColor = OsuTheme.ink; config.image = UIImage(systemName: "chevron.down"); config.imagePlacement = .trailing; config.imagePadding = 16; config.preferredSymbolConfigurationForImage = .init(pointSize: 12, weight: .semibold); config.contentInsets = .init(top: 12, leading: 0, bottom: 12, trailing: 0)
    toggle.configuration = config; toggle.contentHorizontalAlignment = .fill; toggle.accessibilityValue = L10n.text("collapsed")
    toggle.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    content.isHidden = true
    toggle.addAction(UIAction { [weak toggle, weak content] _ in
      guard let toggle, let content else { return }
      content.isHidden.toggle(); toggle.configuration?.image = UIImage(systemName: content.isHidden ? "chevron.down" : "chevron.up"); toggle.accessibilityValue = content.isHidden ? L10n.text("collapsed") : L10n.text("expanded")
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
    if engine == .apple { return L10n.text("idleLocal") }
    return needsCredential ? L10n.text("idleDemo") : L10n.text("idleCloud")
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
    catch { showNotice { L10n.text("keychainLocked") }; return }
    let editor = CloudCredentialController(engine: engine, hasSavedKey: hasKey,
      save: { [credentials] in try credentials.save($0, service) },
      remove: { [credentials] in try credentials.remove(service) }) { [weak self] saved in
      guard let self else { return }
      self.showNotice { [engine = self.engine] in saved ? L10n.text("keySaved") : L10n.text("keyRemoved", engine.credentialTitle) }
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
    log.record("cloud", "synthetic_sample_preparing"); showNotice { L10n.text("testPreparing") }
    sampleTest.prepare { [weak self] data in
      guard let self, self.running, !self.finishing, self.generation == epoch else { return }
      guard let data else { self.stopSession(reason: "sample_unavailable"); self.showNotice { L10n.text("testUnavailable") }; return }
      self.sampleData = data + Data(repeating: 0, count: 32000); self.sampleOffset = 0
      self.log.record("cloud", "synthetic_sample_uploading"); self.showNotice { L10n.text("testingJapanese") }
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
      guard engine.isCloud, try credentials.isPresent(engine.credentialService) else { testingSample = false; showNotice { [engine] in L10n.text("keyRequired", engine.addKeyTitle) }; configureCloudKey(); return }
      log.begin(source: selection.source, target: selection.target); log.snapshot(running: false, pip: false, metrics: [:])
      // Permission can take as long as the user needs. Keep only the local
      // receiver ready until the broadcast authenticates; an idle cloud socket
      // can otherwise expire before any app audio reaches it.
      if testingSample { startPending = true; generation += 1; connectCloud() }
      else { startSession() }
    } catch {
      testingSample = false; updateControls(); showNotice { [engine] in L10n.text("keyReadFailed", engine.credentialTitle) }; log.record("cloud", "credential_unavailable")
    }
  }
  private func connectCloud() {
    guard cloud == nil, !finishing, (running && capture.connected) || (testingSample && startPending) else { return }
    do {
      guard engine.isCloud, let key = try credentials.read(engine.credentialService) else { throw RealtimeFailure.invalidConfiguration }
      startPending = true; updateControls(); showNotice { [engine] in L10n.text("connectingService", engine.displayName) }; log.record("cloud", "connecting")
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
          let recovered = self.cloudRecoveryAttempts > 0 && state == .receiving
          self.showNotice { recovered ? L10n.text("reconnected") : state.message }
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
        self.showNotice { [engine = self.engine] in failure == .authentication ? L10n.text("authFailed", engine.displayName, engine.keySource) : failure == .quota ? L10n.text("rateLimit", engine.displayName) : L10n.text("reconnectFailed") }
      }
      try client.start(key: key, source: selection.source, target: selection.target)
    } catch {
      log.record("cloud", "start_failed"); stopSession(reason: "cloud_start_failed"); showNotice { [engine] in L10n.text("serviceFailed", engine.displayName) }
    }
  }
  private func retryCloud(after failure: RealtimeFailure) -> Bool {
    guard (failure == .transport || failure == .timeout), running, capture.connected, !testingSample, !finishing,
          cloudRecoveryAttempts < 3 else { return false }
    cloudRecoveryAttempts += 1
    let attempt = cloudRecoveryAttempts, epoch = generation
    cloud?.stop(); cloud = nil
    startPending = true
    showNotice { L10n.text("reconnecting", attempt) }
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
    originalHint.text = originalSwitch.isEnabled ? L10n.text("showOriginalHint") : L10n.text("originalUnavailable")
    sampleButton.isEnabled = !busy && engine == .alibaba && ["auto", "ja"].contains(selection.source) && AlibabaProtocol.valid(source: selection.source, target: selection.target)
    sampleButton.configuration?.title = selection.source == "auto" ? L10n.text("testAuto") : L10n.text("testJapanese")
    longSampleButton.isEnabled = sampleButton.isEnabled
    engineSwitch.isEnabled = !busy
    serviceMenu.isEnabled = !busy
    if serviceMenu.configuration?.title != engine.displayName || serviceMenu.accessibilityLanguage != L10n.code {
      serviceMenu.configuration?.title = engine.displayName
      serviceMenu.accessibilityLanguage = L10n.code
      serviceMenu.accessibilityLabel = L10n.text("serviceTitle")
      serviceMenu.accessibilityValue = engine.displayName
      serviceMenu.menu = UIMenu(children: Self.engines.map { service in
        UIAction(title: service.displayName, state: service == engine ? .on : .off) { [weak self] _ in self?.chooseEngine(service) }
      })
    }
    engineSwitch.selectedSegmentIndex = Self.engines.firstIndex(of: engine) ?? 0
    keyButton.isEnabled = !busy; keyButton.isHidden = !engine.isCloud
    let previewing = example.playing
    picture.preview.isHidden = previewing
    example.picture.preview.isHidden = !previewing
    previewTitle.text = previewing ? example.languageLabel : (busy ? L10n.text("liveCaptions") : (hasSession ? L10n.text("preview") : example.languageLabel))
    transport.isHidden = !previewing
    status.isHidden = previewing
    primaryRow.isHidden = previewing
    startButton.isHidden = previewing
    picture.preview.accessibilityHint = !hasSession && !busy ? L10n.text("tapDemo") : nil
    engineDetail.text = engine.isCloud ? (engine == .alibaba ? L10n.text("beijingCloud") : L10n.text("autoCloud")) : L10n.text("onDevice")
    exampleButton.isHidden = busy
    exampleButton.configuration?.title = previewing ? L10n.text("stopDemo") : L10n.text("playDemo")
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
    if finishing { primaryTitle = L10n.text("ending") }
    else if downloading { primaryTitle = L10n.text("preparingPack") }
    else if preparing { primaryTitle = L10n.text("preparing") }
    else if waiting { primaryTitle = L10n.text("reopenPanel") }
    else if running { primaryTitle = L10n.text("stop") }
    else if startPending { primaryTitle = L10n.text("cancelConnect") }
    else if missingKey { primaryTitle = engine.addKeyTitle }
    else if engine == .apple && !waiting && pairState == .checking { primaryTitle = L10n.text("checkingLocal") }
    else if engine == .apple && !waiting && localSources.isEmpty { primaryTitle = L10n.text("recheckLocal") }
    else if engine == .apple && !waiting && !localSources.contains(selection.source) { primaryTitle = L10n.text("selectSource") }
    else if !waiting && localPermission == .denied { primaryTitle = L10n.text("enableSpeech") }
    else if !waiting && localPermission == .restricted { primaryTitle = L10n.text("recheckSpeech") }
    else if needsDownload { primaryTitle = L10n.text("prepareLocal") }
    else if engine == .apple && !waiting && !pairState.canStart { primaryTitle = L10n.text("selectTarget") }
    else { primaryTitle = L10n.text("start") }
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
    secondaryButton.configuration?.title = finishing ? L10n.text("endNow") : L10n.text("cancel")
    if finishing { phaseTitle.text = L10n.text("finishing") }
    else if waiting { phaseTitle.text = L10n.text("waitingBroadcast") }
    else if testingSample { phaseTitle.text = L10n.text("testing") }
    else if running {
      switch lastCaptureState {
      case .waitingForAudio: phaseTitle.text = L10n.text("waitingSound")
      case .silent: phaseTitle.text = L10n.text("silence")
      case .paused: phaseTitle.text = L10n.text("paused")
      default: phaseTitle.text = L10n.text("listening")
      }
    } else { phaseTitle.text = previewing ? L10n.text("offlineDemo") : L10n.text("notListening") }
    // The transcription-only mode must not overwrite the bilingual preference.
    originalSwitch.isOn = originalOnly || picture.showsOriginal
    originalButton.isEnabled = !originalOnly
    originalButton.configuration?.title = originalOnly ? L10n.text("originalOnly") : L10n.text("showOriginal")
    originalButton.configuration?.image = UIImage(systemName: originalSwitch.isOn ? "checkmark.circle.fill" : "circle")
    originalButton.accessibilityLabel = originalOnly ? L10n.text("originalOnly") : L10n.text("showOriginal")
    originalButton.accessibilityValue = originalSwitch.isOn ? L10n.text("enabled") : L10n.text("disabled")
    sourceButton.configuration?.title = selection.source == "auto" ? L10n.text("automatic") : LanguageSelection.display(selection.source)
    sourceButton.configuration?.subtitle = L10n.text("source")
    targetButton.configuration?.title = LanguageSelection.subtitleTitle(selection.target)
    targetButton.configuration?.subtitle = L10n.text("target")
    pipButton.isHidden = !running || testingSample || finishing || !mediaActive || picture.active
    if previewing { serviceHint.text = L10n.text("demoPrivacy") }
    else if finishing { serviceHint.text = L10n.text("finishingNotice") }
    else if waiting {
      let privacy = engine.isCloud ? L10n.text("willUpload", engine.recipient) : L10n.text("staysLocal")
      serviceHint.text = L10n.text("selectBroadcast") + privacy
    }
    else if capture.connected {
      let privacy = engine.isCloud ? L10n.text("uploading", engine.recipient) : L10n.text("staysLocal")
      serviceHint.text = privacy + L10n.text("closePiPNotice")
    }
    else if engine.isCloud {
      let local = offerLocal ? L10n.text("localPrivacy") : ""
      serviceHint.text = local + L10n.text("cloudPrivacy", engine.recipient) + (pairState.canStart ? "" : L10n.text("invalidPairHint"))
    }
    else if pairState == .checking { serviceHint.text = L10n.text("checkingApple") }
    else if localSources.isEmpty { serviceHint.text = L10n.text("noSources") }
    else if !localSources.contains(selection.source) { serviceHint.text = L10n.text("unsupportedSource") }
    else if localPermission == .denied { serviceHint.text = L10n.text("speechDenied") }
    else if localPermission == .restricted { serviceHint.text = L10n.text("speechRestricted") }
    else { serviceHint.text = pairState.canStart ? L10n.text("localAudio") : pairState.message }
    if engine.isCloud {
      keyButton.configuration?.title = engine.credentialTitle
      keyButton.configuration?.subtitle = hasKey == nil ? L10n.text("keychainUnavailable") : (missingKey ? L10n.text("noKey") : L10n.text("savedKey"))
      languageStatus.text = L10n.text("cloudPolicy", engine.model, engine.recipient)
      return
    }
    languageStatus.text = (localSources.contains(selection.source) ? L10n.text("speechAvailable") : L10n.text("speechUnavailable")) + pairState.message
  }
  @objc private func refreshPressed() { guard !running && !startPending && !downloading else { return }; refreshLanguages() }
  private func choose(_ value: LanguageSelection) {
    guard !running && !startPending && !downloading else { return }
    stopExample()
    selection = engine == .apple ? value.localSelection : value; translator = nil
    let prefix = engine.languagePrefix
    UserDefaults.standard.set(selection.source, forKey: prefix + "source"); UserDefaults.standard.set(selection.target, forKey: prefix + "target")
    if engine == .apple && !value.target.isEmpty && selection.target.isEmpty { showNotice { L10n.text("switchedOriginal") } }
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
    let picker = LanguagePicker(title: source ? L10n.text("sourceLanguage") : L10n.text("targetLanguage"), choices: source ? sourceChoices : targetChoices,
                                selected: source ? selection.source : selection.target) { [weak self] id in
      guard let self, self.engine == selectedEngine else { return }
      let options = source ? self.sourceChoices : self.targetChoices
      guard options.contains(where: { $0.id == id && $0.enabled }) else { return }
      self.choose(.init(source: source ? id : self.selection.source, target: source ? self.selection.target : id))
    }
    if !source && selectedEngine == .apple { appleTargetPicker = picker }
    present(OsuUI.sheet(picker), animated: true)
  }
  private func refreshLanguages() {
    example.configure(selection, idle: hasSession ? nil : picture)
    catalogRevision += 1; let revision = catalogRevision; let captured = selection
    catalogTask?.cancel(); pairState = .checking
    if engine.isCloud {
      localSources = []
      sourceChoices = engine.sources.map { ($0, $0 == "auto" ? L10n.text("automatic") : LanguageSelection.display($0), $0 != selection.target) }
      targetChoices = engine.targets.map { ($0, LanguageSelection.subtitleTitle($0), $0 != selection.source) }
      pairState = engine.valid(source: selection.source, target: selection.target) ? .installed : .unsupported
      updateControls(); log.record("language", "\(engine.rawValue)_selected", source: selection.source, target: selection.target); return
    }
    let locales = SFSpeechRecognizer.supportedLocales().sorted { LanguageSelection.display($0.identifier) < LanguageSelection.display($1.identifier) }
    localSources = Set(locales.filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }.map(\.identifier))
    sourceChoices = locales.map { locale in
      let available = localSources.contains(locale.identifier)
      return (locale.identifier, LanguageSelection.display(locale.identifier) + (available ? "" : L10n.text("unavailableLocal")), available)
    }
    sourceChoices.sort { $0.enabled && !$1.enabled }
    targetChoices = [("", L10n.text("showOnlyOriginal"), true)]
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
        self.targetChoices = [("", L10n.text("showOnlyOriginal"), true)] + identifiers.sorted {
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
      showNotice { L10n.text("missingExtension") }
      return
    }
    if engine.isCloud && !pairState.canStart { showNotice { L10n.text("invalidPair") }; return }
    if engine.isCloud { startCloud(); return }
    guard pairState.canStart && localSources.contains(selection.source) else { showNotice { L10n.text("languageUnavailable") }; openSettings(); return }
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
        case "failed", "listener_failed", "authentication_timeout": self.stopSession(reason: event); self.showNotice { L10n.text("captureInterrupted") }; return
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
          self.log.record("audio", "delivery_overflow"); self.stopSession(reason: "audio_overflow"); self.showNotice { L10n.text("overflow") }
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
    if state == .lost { stopSession(reason: "broadcast_lost"); showNotice { state.message } }
  }
  private func activateCapturedMedia() {
    guard running, !finishing, !testingSample, capture.connected, !mediaActive else { return }
    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
      try AVAudioSession.sharedInstance().setActive(true); mediaActive = true
    } catch { log.record("audio", "start_failed", error: error); stopSession(reason: "media_failed"); showNotice { L10n.text("pipFailed") }; return }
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
        self.stopSession(reason: "picture_handoff_expired"); self.showNotice { L10n.text("pipExpired") }
      } else {
        self.stopSession(reason: "broadcast_wait_expired"); self.showNotice { L10n.text("broadcastExpired") }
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
      log.record("speech", "local_unavailable"); showNotice { L10n.text("recognitionUnavailable") }; updateControls(); return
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
    } catch { log.record("transport", "start_failed", error: error); receiver.stop(); cloud?.stop(); cloud = nil; testingSample = false; updateControls(); showNotice { L10n.text("captureFailed") }; return }
    hasSession = true
    capture.start(); lastCaptureState = .idle; running = true; sourceFinals = 0; translationFinals = 0; cloudBytes = 0; receivedFrames = 0; seconds = 0; peak = 0; recognitionUpdates = 0; translationUpdates = 0; recognitionRestarts = 0; translationMS = 0; appleStream = engine == .apple ? AppleCaptionStream() : nil; translationBusy = false; sessionStarted = Date(); lastAudio = .distantPast; lastJournal = .distantPast
    if !testingSample { broadcastRequested = true; beginCaptureHandoff() }
    transcript.text = L10n.text("waitingSource"); translation.text = selection.target.isEmpty ? L10n.text("showOnlyOriginal") : L10n.text("waitingTarget")
    picture.resetLyrics(original: L10n.text("waitingAppAudio"), translated: selection.target.isEmpty ? L10n.text("showOnlyOriginal") : L10n.text("waitingTranslation"), translationEnabled: !selection.target.isEmpty)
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
        if let error { self.log.record("speech", "task_failed", error: error); self.showNotice { L10n.text("retryRecognition") } }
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
        self.showNotice { L10n.text("translationUnavailable") }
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
    let caption = running ? L10n.text("currentSession") : L10n.text("lastSession")
    counts.text = receivedFrames == 0 ? L10n.text("noAudio") : caption + L10n.text("metrics", String(format: "%.1f", locale: L10n.locale, seconds), recognitionUpdates, translationUpdates)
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
    copyDiagnosticsButton.configuration?.title = L10n.text("copied")
    showDiagnosticFeedback(L10n.text("copiedNotice"))
  }
  @objc private func exportDiagnostics() {
    do {
      let url = try log.export(); let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      let source = presenter.view!
      sheet.popoverPresentationController?.sourceView = source; sheet.popoverPresentationController?.sourceRect = CGRect(x: source.bounds.midX, y: source.bounds.midY, width: 1, height: 1)
      presenter.present(sheet, animated: true)
    } catch { showDiagnosticFeedback(L10n.text("exportFailed")) }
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
      self.showNotice { L10n.text("incomplete") }
    }
    guard finishBackgroundTask != .invalid else {
      log.record("cloud", "finish_background_unavailable"); stopSession(reason: reason)
      showNotice { L10n.text("incomplete") }
      return
    }
    endCaptureHandoff()
    receiver.stop(); audioDelivery?.cancel(); capture.stop(); sampleTest.cancel(); sampleTimer?.invalidate(); sampleTimer = nil; sampleData.removeAll()
    // Persist the stopped capture even if the system later terminates the app.
    writeSnapshot(); picture.stop()
    if mediaActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); mediaActive = false }
    showNotice { L10n.text("stopping") }; updateControls(); log.record("cloud", "finishing")
    client.finish { [weak self, weak client] confirmed in
      guard let self, let client, self.cloud === client, self.generation == epoch else { return }
      self.log.record("cloud", confirmed ? "finish_confirmed" : "finish_incomplete", metrics: self.metrics)
      let sampleOK = confirmed && self.sourceFinals > 0 && self.translationFinals > 0
      let completedSample = sample && reason == "sample_complete"
      if sample { self.log.record("cloud", completedSample ? (sampleOK ? "synthetic_sample_passed" : "synthetic_sample_incomplete") : "synthetic_sample_stopped", metrics: self.metrics) }
      self.stopSession(reason: reason)
      if completedSample { self.showNotice { sampleOK ? L10n.text("testComplete") : L10n.text("testIncomplete") } }
      else if !confirmed { self.showNotice { L10n.text("incomplete") } }
      else if self.picture.hasVisibleCaption {
        self.showNotice { reason == "broadcast_ended" ? L10n.text("broadcastLast") : L10n.text("endedLast") }
      } else { self.showNotice { L10n.text("endedStopped") } }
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
    guard running else { if wasPending { log.record("session", reason); log.snapshot(running: false, pip: false, metrics: [:]); showNotice { L10n.text("connectCancelled") } }; picture.stop(); updateControls(); return }
    running = false; recognitionGeneration += 1
    heartbeat?.invalidate(); heartbeat = nil; receiver.stop(); request?.endAudio(); request = nil; recognition?.cancel(); recognition = nil
    translationWork?.cancel(); translationWork = nil; translationBusy = false; appleStream = nil
    if #available(iOS 26.0, *) { translator?.cancel() }; translator = nil
    picture.stop()
    picture.finishPreview()
    if mediaActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); mediaActive = false }
    log.record("session", reason, metrics: metrics); writeSnapshot(); updateControls(); updateCounts()
    showNotice { L10n.text(cancelledWait ? "cancelled" : "stopped") }
    refreshLanguages()
    if cancelledWait { revealLanguagePair() }
  }
  private func endFinishBackgroundTask() {
    guard finishBackgroundTask != .invalid else { return }
    let task = finishBackgroundTask; finishBackgroundTask = .invalid
    backgroundTasks.end(task)
  }
  private var notice: (() -> String)?
  private func showNotice(_ render: @escaping () -> String) {
    setStatus(render())
    notice = render
  }
  private func setStatus(_ text: String) {
    notice = nil
    statusBeforePreview = text
    if !example.playing { status.text = text }
  }
}
