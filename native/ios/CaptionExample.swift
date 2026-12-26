import UIKit

/// Authored text only. Stepping back must not rewind the live caption IDs.
@MainActor final class CaptionExample {
  let picture = SubtitlePicture()
  private var timer: Timer?
  private var sequence = 0
  private var index = 0
  // Fixed, handwritten dialogue. A missing language never starts a provider.
  static let dialogue: [String: [String]] = [
    "ja": ["次は、海の見える駅です。", "右側の窓を見てください。", "あの白い灯台、見える？", "ここで降りて、少し歩こう。"],
    "zh": ["下一站，能看见海。", "请看右边的车窗。", "看见那座白色灯塔了吗？", "在这里下车，走走吧。"],
    "zh_tw": ["下一站，能看見海。", "請看右邊的車窗。", "看見那座白色燈塔了嗎？", "在這裡下車，走走吧。"],
    "en": ["You can see the sea at the next stop.", "Look out the window on your right.", "See that white lighthouse?", "Let’s get off here and walk."],
    "fr": ["Au prochain arrêt, on verra la mer.", "Regarde par la fenêtre à droite.", "Tu vois le phare blanc ?", "On descend ici pour se balader ?"],
    "es": ["En la próxima parada se ve el mar.", "Mira por la ventana de la derecha.", "¿Ves ese faro blanco?", "Bajemos aquí a dar un paseo."],
    "ko": ["다음 역에서는 바다가 보여요.", "오른쪽 창밖을 보세요.", "저 하얀 등대가 보여요?", "여기서 내려서 조금 걸어요."],
    "de": ["Am nächsten Halt sieht man das Meer.", "Schau rechts aus dem Fenster.", "Siehst du den weißen Leuchtturm?", "Steigen wir hier aus und gehen ein Stück."],
    "it": ["Alla prossima fermata si vede il mare.", "Guarda dal finestrino a destra.", "Vedi quel faro bianco?", "Scendiamo qui e facciamo due passi."],
    "pt": ["Na próxima parada já se vê o mar.", "Olhe pela janela à direita.", "Está vendo aquele farol branco?", "Vamos descer aqui e caminhar um pouco."],
    "ru": ["На следующей станции видно море.", "Посмотри в окно справа.", "Видишь тот белый маяк?", "Давай выйдем здесь и прогуляемся."],
    "hi": ["अगले स्टेशन से समुद्र दिखेगा।", "दाईं खिड़की से बाहर देखो।", "वह सफ़ेद लाइटहाउस दिख रहा है?", "चलो यहाँ उतरकर थोड़ा पैदल चलें।"],
    "vi": ["Đến ga sau là thấy biển rồi.", "Nhìn ra cửa sổ bên phải nhé.", "Thấy ngọn hải đăng màu trắng kia không?", "Mình xuống đây đi bộ một chút nhé."],
    "id": ["Dari stasiun berikutnya kita bisa melihat laut.", "Lihat ke luar jendela di sebelah kanan.", "Lihat mercusuar putih itu?", "Ayo turun di sini dan jalan sebentar."]
  ]
  private var lines: [(String, String)] = []
  private(set) var isFallback = false
  private(set) var languageLabel = ""
  private var translated = true

  func configure(_ selection: LanguageSelection, idle: SubtitlePicture?) {
    guard !playing else { return }
    func key(_ locale: String) -> String {
      if locale == "zh_tw" || locale.hasPrefix("zh-Hant") { return "zh_tw" }
      return locale.split(separator: "-").first.map(String.init) ?? ""
    }
    let output = key(selection.target)
    let input = selection.source == "auto" ? (output == "ja" ? "en" : "ja") : key(selection.source)
    translated = !selection.target.isEmpty
    isFallback = Self.dialogue[input] == nil || (translated && Self.dialogue[output] == nil)
    let source = isFallback ? "ja" : input
    let target = isFallback ? "zh" : output
    let original = Self.dialogue[source]!
    lines = Array(zip(original, translated ? Self.dialogue[target]! : original))
    languageLabel = isFallback ? (translated ? "日中示例" : "日语示例") : (translated ? "离线试读" : "原文试读")
    idle?.resetLyrics(original: lines[0].0, translated: lines[0].1, translationEnabled: translated)
  }
  private(set) var playing = false
  var paused: Bool { playing && timer == nil }
  var onChange: ((_ index: Int, _ count: Int, _ paused: Bool) -> Void)?

  func play(showsOriginal: Bool, size: CaptionSize) {
    guard !playing, !lines.isEmpty else { return }
    playing = true
    picture.resetLyrics(original: "", translated: "", translationEnabled: translated)
    picture.showsOriginal = showsOriginal
    picture.captionSize = size
    index = 0
    startTimer()
    display()
  }
  private func startTimer() {
    let timer = Timer(timeInterval: 3.5, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      MainActor.assumeIsolated { self.step(1) }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  func togglePause() {
    guard playing else { return }
    if paused { startTimer() } else { timer?.invalidate(); timer = nil }
    onChange?(index, lines.count, paused)
  }
  func stop() {
    playing = false
    timer?.invalidate(); timer = nil
    picture.resetLyrics(original: "", translated: "")
  }
  func step(_ offset: Int) {
    guard playing else { return }
    index = (index + offset + lines.count) % lines.count
    timer?.fireDate = Date().addingTimeInterval(3.5)
    display()
  }
  private func display() {
    let line = lines[index]
    sequence += 1
    let id = String(sequence)
    picture.updateOriginal(line.0, id: id, final: true)
    if translated { picture.updateTranslation(line.1, id: id, final: true) }
    onChange?(index, lines.count, paused)
  }
}

/// The same commands are available by swipe, by button, and through VoiceOver.
@MainActor final class ExampleTransport: UIStackView {
  private let pause = UIButton(type: .system)
  private let progress = UIPageControl()
  private let sample: CaptionExample

  init(sample: CaptionExample) {
    self.sample = sample
    super.init(frame: .zero)
    alignment = .center
    spacing = 2
    progress.isUserInteractionEnabled = false
    progress.pageIndicatorTintColor = OsuTheme.line
    progress.currentPageIndicatorTintColor = OsuTheme.accent
    progress.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    progress.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let previous = UIButton(type: .system), next = UIButton(type: .system)
    for (control, id, label, icon, action) in [
      (previous, "previous", "上一句", "backward.end.fill", #selector(back)),
      (pause, "pause", "暂停示例", "pause.fill", #selector(toggle)),
      (next, "next", "下一句", "forward.end.fill", #selector(forward))
    ] {
      var config = UIButton.Configuration.plain()
      config.preferredSymbolConfigurationForImage = .init(pointSize: 16, weight: .medium)
      config.image = UIImage(systemName: icon)
      config.baseForegroundColor = OsuTheme.accent
      control.configuration = config
      control.accessibilityLabel = label
      control.accessibilityIdentifier = "home.example.\(id)"
      control.addTarget(self, action: action, for: .touchUpInside)
      control.widthAnchor.constraint(equalToConstant: 48).isActive = true
      let height = control.heightAnchor.constraint(equalToConstant: 44)
      height.priority = .init(999); height.isActive = true
      addArrangedSubview(control)
    }
    insertArrangedSubview(progress, at: 0)
    sample.onChange = { [weak self] index, total, paused in
      guard let self else { return }
      self.progress.numberOfPages = total; self.progress.currentPage = index
      self.progress.accessibilityValue = "第 \(index + 1) 句，共 \(total) 句"
      self.pause.configuration?.image = UIImage(systemName: paused ? "play.fill" : "pause.fill")
      self.pause.accessibilityLabel = paused ? "继续示例" : "暂停示例"
    }
    let preview = sample.picture.preview
    preview.accessibilityHint = "轻点可暂停或继续，左右轻扫可切换句子。"
    preview.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
    let left = UISwipeGestureRecognizer(target: self, action: #selector(forward))
    left.direction = .left
    preview.addGestureRecognizer(left)
    preview.addGestureRecognizer(UISwipeGestureRecognizer(target: self, action: #selector(back)))
  }
  required init(coder: NSCoder) { fatalError("Use init(sample:)") }
  @objc private func back() { sample.step(-1) }
  @objc private func forward() { sample.step(1) }
  @objc private func toggle() { sample.togglePause() }
}
