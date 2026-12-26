import UIKit

extension SubtitleEngine {
  var credentialTitle: String { self == .alibaba ? "阿里云密钥" : "\(displayName) 密钥" }
  var addKeyTitle: String { self == .alibaba ? "添加阿里云密钥" : "添加 \(credentialTitle)" }
  var recipient: String {
    switch self {
    case .alibaba: return "阿里云（北京）"
    case .gemini: return "Google Gemini"
    default: return displayName
    }
  }
  var keySource: String {
    switch self {
    case .alibaba: return "阿里云百炼北京地域"
    case .openAI: return "OpenAI Platform"
    case .gemini: return "Google AI Studio"
    case .apple: return ""
    }
  }
  fileprivate var keyURL: URL? {
    switch self {
    case .alibaba: return URL(string: "https://help.aliyun.com/zh/model-studio/get-api-key")
    case .openAI: return URL(string: "https://platform.openai.com/api-keys")
    case .gemini: return URL(string: "https://aistudio.google.com/apikey")
    case .apple: return nil
    }
  }
}

final class CloudCredentialController: UIViewController, UITextFieldDelegate {
  private let engine: SubtitleEngine
  private let hasSavedKey: Bool
  private let saveKey: (String) throws -> Void
  private let removeKey: () throws -> Void
  private let onChanged: (Bool) -> Void
  private let field = UITextField()
  private let feedback = UILabel()
  private let saveButton = UIButton(type: .system)
  private let scroll = UIScrollView()
  private var lastViewportSize = CGSize.zero
  private let confirmation = UIStackView()
  private let removalFeedback = UILabel()
  private let removeButton = UIButton(type: .system)

  init(engine: SubtitleEngine, hasSavedKey: Bool, save: @escaping (String) throws -> Void,
       remove: @escaping () throws -> Void, onChanged: @escaping (Bool) -> Void) {
    self.engine = engine; self.hasSavedKey = hasSavedKey
    saveKey = save; removeKey = remove; self.onChanged = onChanged
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("Use init()") }

  private func label(_ text: String, style: UIFont.TextStyle, color: UIColor = OsuTheme.muted) -> UILabel {
    let l = UILabel(); l.text = text; l.numberOfLines = 0; l.textColor = color
    l.font = .preferredFont(forTextStyle: style); l.adjustsFontForContentSizeCategory = true
    return l
  }
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = OsuTheme.background
    title = engine.credentialTitle
    navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
    navigationController?.navigationBar.tintColor = OsuTheme.accent
    scroll.keyboardDismissMode = .interactive; scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)

    let heading = label(hasSavedKey ? "更换密钥" : "连接 \(engine.displayName)", style: .title2, color: OsuTheme.ink)
    heading.accessibilityTraits.insert(.header); stack.addArrangedSubview(heading)
    let disclosure = UIStackView(); disclosure.axis = .vertical; disclosure.spacing = 8
    disclosure.backgroundColor = OsuTheme.soft; disclosure.layer.cornerRadius = 18; disclosure.layer.cornerCurve = .continuous
    disclosure.isLayoutMarginsRelativeArrangement = true
    disclosure.directionalLayoutMargins = .init(top: 16, leading: 16, bottom: 16, trailing: 16)
    let model = label(engine.model, style: .subheadline, color: OsuTheme.accent)
    model.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium), maximumPointSize: 22)
    model.lineBreakMode = .byCharWrapping; model.accessibilityIdentifier = "credential.model"
    let destination = label("音频会在广播开始后发送到 \(engine.recipient)，由你的账户按用量计费。保存密钥不会发起请求。", style: .subheadline, color: OsuTheme.ink)
    destination.accessibilityIdentifier = "credential.destination"
    disclosure.addArrangedSubview(model); disclosure.addArrangedSubview(destination); stack.addArrangedSubview(disclosure)

    let fieldTitle = label("\(engine.keySource) API Key", style: .headline, color: OsuTheme.ink)
    stack.addArrangedSubview(fieldTitle); stack.setCustomSpacing(8, after: fieldTitle)
    field.placeholder = hasSavedKey ? "粘贴新的 API Key" : "粘贴 API Key"
    field.accessibilityLabel = fieldTitle.text; field.accessibilityIdentifier = "credential.input"
    field.isSecureTextEntry = true; field.autocorrectionType = .no; field.autocapitalizationType = .none
    field.spellCheckingType = .no; field.smartQuotesType = .no; field.smartDashesType = .no
    field.font = .preferredFont(forTextStyle: .body); field.adjustsFontForContentSizeCategory = true
    field.returnKeyType = .done; field.enablesReturnKeyAutomatically = true; field.delegate = self
    field.backgroundColor = OsuTheme.surface; field.tintColor = OsuTheme.accent; field.textColor = OsuTheme.ink
    field.layer.cornerRadius = 14; field.layer.cornerCurve = .continuous; field.clearButtonMode = .whileEditing
    field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1)); field.leftViewMode = .always
    field.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
    field.addTarget(self, action: #selector(edited), for: .editingChanged); stack.addArrangedSubview(field)
    feedback.numberOfLines = 0; feedback.font = .preferredFont(forTextStyle: .footnote)
    feedback.adjustsFontForContentSizeCategory = true; feedback.accessibilityIdentifier = "credential.feedback"
    feedback.isHidden = true; stack.addArrangedSubview(feedback); stack.setCustomSpacing(8, after: field)
    stack.addArrangedSubview(label("密钥只保存在本机系统钥匙串。不同服务的密钥分开存放。" + (hasSavedKey ? "保存后才会替换原密钥。" : ""), style: .footnote))

    if let url = engine.keyURL {
      let help = UIButton(type: .system); var config = UIButton.Configuration.plain()
      config.title = "获取 API Key"; config.baseForegroundColor = OsuTheme.accent
      config.image = UIImage(systemName: "arrow.up.right"); config.imagePlacement = .trailing; config.imagePadding = 8
      config.contentInsets = .zero; help.configuration = config; help.contentHorizontalAlignment = .leading
      help.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      help.accessibilityHint = "打开\(engine.keySource)网站"
      help.addAction(UIAction { _ in UIApplication.shared.open(url) }, for: .touchUpInside)
      stack.addArrangedSubview(help)
    }
    if hasSavedKey { addRemoval(to: stack) }
    var config = UIButton.Configuration.filled(); config.title = "保存密钥"
    config.baseBackgroundColor = OsuTheme.accent; config.baseForegroundColor = OsuTheme.onAccent
    config.cornerStyle = .large; config.contentInsets = .init(top: 16, leading: 24, bottom: 16, trailing: 24)
    saveButton.configuration = config; saveButton.accessibilityIdentifier = "credential.save"
    saveButton.addTarget(self, action: #selector(save), for: .touchUpInside)
    saveButton.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(saveButton)
    saveButton.setContentCompressionResistancePriority(.required, for: .vertical)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      saveButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      saveButton.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -16),
      saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
    ])
    edited()
  }
  private func addRemoval(to stack: UIStackView) {
    var config = UIButton.Configuration.plain(); config.title = "移除已保存密钥"
    config.baseForegroundColor = .systemRed; config.contentInsets = .zero
    removeButton.configuration = config; removeButton.contentHorizontalAlignment = .leading
    removeButton.accessibilityIdentifier = "credential.remove"
    removeButton.addTarget(self, action: #selector(confirmRemoval), for: .touchUpInside)
    let prompt = label("移除 \(engine.credentialTitle)？下次使用此服务时需重新添加。", style: .subheadline, color: OsuTheme.ink)
    let keep = UIButton(type: .system), confirm = UIButton(type: .system)
    var keepConfig = UIButton.Configuration.tinted(); keepConfig.title = "保留密钥"; keepConfig.baseForegroundColor = OsuTheme.accent
    keep.configuration = keepConfig; keep.accessibilityIdentifier = "credential.keep"
    keep.addTarget(self, action: #selector(keepKey), for: .touchUpInside)
    var confirmConfig = UIButton.Configuration.tinted(); confirmConfig.title = "确认移除"; confirmConfig.baseForegroundColor = .systemRed
    confirm.configuration = confirmConfig; confirm.accessibilityIdentifier = "credential.confirmRemoval"
    confirm.addTarget(self, action: #selector(remove), for: .touchUpInside)
    for button in [removeButton, keep, confirm] {
      let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      height.priority = .init(999); height.isActive = true
    }
    removalFeedback.numberOfLines = 0; removalFeedback.font = .preferredFont(forTextStyle: .footnote)
    removalFeedback.textColor = .systemRed; removalFeedback.adjustsFontForContentSizeCategory = true
    removalFeedback.accessibilityIdentifier = "credential.removalFeedback"; removalFeedback.isHidden = true
    confirmation.axis = .vertical; confirmation.spacing = 12; confirmation.isHidden = true
    [prompt, removalFeedback, keep, confirm].forEach { confirmation.addArrangedSubview($0) }
    stack.addArrangedSubview(removeButton); stack.addArrangedSubview(confirmation)
  }
  private func reveal(_ item: UIView) {
    view.layoutIfNeeded()
    scroll.scrollRectToVisible(item.convert(item.bounds, to: scroll).insetBy(dx: 0, dy: -12), animated: true)
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard scroll.bounds.size != lastViewportSize else { return }
    lastViewportSize = scroll.bounds.size
    if field.isFirstResponder { revealInput() }
  }
  private func revealInput() {
    let input = field.convert(field.bounds, to: scroll)
    let message = feedback.convert(feedback.bounds, to: scroll)
    let region = feedback.isHidden ? input : input.union(message)
    scroll.scrollRectToVisible(region.insetBy(dx: 0, dy: -4), animated: false)
  }
  func textFieldDidBeginEditing(_ textField: UITextField) {
    revealInput()
  }
  @objc private func edited() {
    let value = field.text ?? "", valid = CloudCredentialStore.isValid(value)
    saveButton.isEnabled = valid
    let wasHidden = feedback.isHidden
    feedback.text = "请检查密钥长度和空格"
    feedback.textColor = OsuTheme.muted; feedback.isHidden = value.isEmpty || valid
    navigationController?.isModalInPresentation = !value.isEmpty
    if field.isFirstResponder && wasHidden != feedback.isHidden {
      view.layoutIfNeeded()
      revealInput()
    }
  }
  @objc private func save() {
    let value = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard CloudCredentialStore.isValid(value) else { edited(); return }
    do { try saveKey(value); field.text = ""; view.endEditing(true); dismiss(animated: true) { [onChanged] in onChanged(true) } }
    catch {
      feedback.text = "未能保存到系统钥匙串。输入已保留，请重试。"
      feedback.textColor = .systemRed; feedback.isHidden = false; reveal(feedback)
      UIAccessibility.post(notification: .announcement, argument: feedback.text)
    }
  }
  @objc private func cancel() { field.text = ""; view.endEditing(true); dismiss(animated: true) }
  @objc private func confirmRemoval() {
    view.endEditing(true); field.isEnabled = false; saveButton.isEnabled = false
    removeButton.isHidden = true; confirmation.isHidden = false
    reveal(confirmation); UIAccessibility.post(notification: .layoutChanged, argument: confirmation.arrangedSubviews.first)
  }
  @objc private func keepKey() {
    confirmation.isHidden = true; removalFeedback.isHidden = true; removeButton.isHidden = false
    field.isEnabled = true; edited(); reveal(removeButton)
    UIAccessibility.post(notification: .layoutChanged, argument: removeButton)
  }
  @objc private func remove() {
    guard !confirmation.isHidden else { return }
    do { try removeKey(); field.text = ""; dismiss(animated: true) { [onChanged] in onChanged(false) } }
    catch {
      removalFeedback.text = "未能移除密钥，请重试。"; removalFeedback.isHidden = false; reveal(removalFeedback)
      UIAccessibility.post(notification: .announcement, argument: removalFeedback.text)
    }
  }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if saveButton.isEnabled { save() }
    else {
      textField.resignFirstResponder()
      if !feedback.isHidden { reveal(feedback); UIAccessibility.post(notification: .announcement, argument: feedback.text) }
    }
    return false
  }
}
