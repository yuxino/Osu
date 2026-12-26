import UIKit

@MainActor final class LanguagePicker: UITableViewController, UISearchBarDelegate {
  typealias Choice = (id: String, title: String, enabled: Bool)
  private var choices: [Choice]
  private let selected: String
  private let onSelect: (String) -> Void
  private var names: [String]
  private var visible: [Int]
  private let search = UISearchBar()
  private let empty = UILabel()
  private var closing = false
  private let interface: Bool

  init(title: String, choices: [Choice], selected: String, interface: Bool = false, onSelect: @escaping (String) -> Void) {
    self.interface = interface
    self.choices = choices
    self.selected = selected
    self.onSelect = onSelect
    visible = Array(choices.indices)
    names = Self.searchNames(for: choices)
    super.init(style: .insetGrouped)
    self.title = title
  }
  private static func searchNames(for choices: [Choice]) -> [String] {
    // Index both the localized menu title and names people might type on
    // their current keyboard. The displayed title always comes from the host.
    choices.map { choice in
      guard !choice.id.isEmpty, choice.id != "auto" else { return choice.title + " " + choice.id }
      let code = choice.id.replacingOccurrences(of: "_", with: "-")
      let english = Locale(identifier: "en").localizedString(forIdentifier: code) ?? ""
      let native = Locale(identifier: code).localizedString(forIdentifier: code) ?? ""
      let local = L10n.locale.localizedString(forIdentifier: code) ?? ""
      return [choice.title, choice.id, code, english, native, local].joined(separator: " ")
    }
  }

  // Apple can finish loading supported targets while this sheet is open.
  // Keep the same sheet, original-only row, search query and selected ID.
  func replaceChoices(_ updated: [Choice]) {
    guard !closing else { return }
    choices = updated
    names = Self.searchNames(for: updated)
    guard isViewLoaded else { visible = Array(choices.indices); return }
    searchBar(search, textDidChange: search.text ?? "")
  }

  required init?(coder: NSCoder) { fatalError("Use init(title:choices:selected:onSelect:)") }

  override func viewDidLoad() {
    super.viewDidLoad()
    OsuUI.localize(view)
    navigationController?.navigationBar.tintColor = OsuTheme.accent
    let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() })
    close.accessibilityIdentifier = "language.close"
    close.accessibilityLabel = L10n.text("close")
    navigationItem.rightBarButtonItem = close
    navigationItem.largeTitleDisplayMode = .never

    tableView.accessibilityIdentifier = interface ? "interface.list" : "language.list"
    if interface {
      let explanation = OsuUI.label(L10n.text("interfaceHint") + "\n" + L10n.text("systemNotice"), style: .footnote)
      explanation.textAlignment = .natural
      explanation.isAccessibilityElement = true
      let foot = UIStackView(arrangedSubviews: [explanation])
      foot.isLayoutMarginsRelativeArrangement = true
      foot.directionalLayoutMargins = .init(top: 12, leading: 20, bottom: 20, trailing: 20)
      tableView.tableFooterView = foot
    }
    tableView.backgroundColor = OsuTheme.background
    tableView.separatorColor = OsuTheme.line
    tableView.keyboardDismissMode = .interactive
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 52
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "language")
    search.delegate = self
    search.searchBarStyle = .minimal
    search.placeholder = L10n.text("languageSearch")
    search.tintColor = OsuTheme.accent
    search.searchTextField.accessibilityIdentifier = "language.search"
    search.searchTextField.backgroundColor = OsuTheme.surface
    search.searchTextField.textColor = OsuTheme.ink
    search.autocorrectionType = .no
    search.autocapitalizationType = .none
    search.sizeToFit()
    tableView.tableHeaderView = search

    empty.text = L10n.text("languageEmpty")
    empty.accessibilityIdentifier = "language.empty"
    empty.textAlignment = .center
    empty.font = .preferredFont(forTextStyle: .body)
    empty.adjustsFontForContentSizeCategory = true
    empty.numberOfLines = 0
    empty.textColor = OsuTheme.muted
    tableView.backgroundView = empty
    empty.isHidden = !visible.isEmpty
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let footer = tableView.tableFooterView else { return }
    let size = footer.systemLayoutSizeFitting(CGSize(width: tableView.bounds.width, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    if abs(footer.frame.height - size.height) > 0.5 {
      footer.frame.size = size
      tableView.tableFooterView = footer
    }
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    visible = choices.indices.filter { query.isEmpty || names[$0].localizedStandardContains(query) }
    empty.isHidden = !visible.isEmpty
    tableView.reloadData()
    tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
  }
  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    visible.count
  }
  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "language", for: indexPath)
    let choice = choices[visible[indexPath.row]]
    let checked = choice.id == selected
    var content = cell.defaultContentConfiguration()
    content.text = choice.title
    content.textProperties.font = .preferredFont(forTextStyle: .body)
    content.textProperties.adjustsFontForContentSizeCategory = true
    content.textProperties.numberOfLines = 0
    content.textProperties.color = choice.enabled ? OsuTheme.ink : OsuTheme.muted
    content.directionalLayoutMargins.top = 14
    content.directionalLayoutMargins.bottom = 14
    cell.contentConfiguration = content
    cell.backgroundColor = OsuTheme.surface
    cell.tintColor = OsuTheme.accent
    cell.accessoryType = checked ? .checkmark : .none
    cell.selectionStyle = choice.enabled ? .default : .none
    cell.accessibilityLanguage = interface && choice.id != L10n.system ? choice.id : L10n.code
    cell.accessibilityIdentifier = (interface ? "interface.choice." : "language.choice.") + (choice.id.isEmpty ? "original" : choice.id)
    cell.accessibilityTraits = .button
    if checked { cell.accessibilityTraits.insert(.selected) }
    if !choice.enabled { cell.accessibilityTraits.insert(.notEnabled) }
    return cell
  }
  override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
    choices[visible[indexPath.row]].enabled ? indexPath : nil
  }
  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    let choice = choices[visible[indexPath.row]]
    guard choice.enabled else { return }
    close(selectedID: choice.id)
  }
  private func close(selectedID: String? = nil) {
    guard !closing else { return }
    closing = true
    view.endEditing(true)
    dismiss(animated: true) { [onSelect] in
      if let selectedID { onSelect(selectedID) }
    }
  }
}
