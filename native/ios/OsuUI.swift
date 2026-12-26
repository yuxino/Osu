import UIKit

/// Native controls shared by the home screen, service editor and settings.
@MainActor enum OsuUI {
  static let gutter: CGFloat = 24
  static let spacing: CGFloat = 16
  static let touchHeight: CGFloat = 48

  static func localize(_ view: UIView) {
    view.traitOverrides.layoutDirection = L10n.rtl ? .rightToLeft : .leftToRight
    view.semanticContentAttribute = L10n.rtl ? .forceRightToLeft : .forceLeftToRight
    view.accessibilityLanguage = L10n.code
  }

  static func card(_ color: UIColor = OsuTheme.surface) -> UIStackView {
    let group = UIStackView()
    group.axis = .vertical; group.spacing = 10
    group.backgroundColor = color; group.layer.cornerRadius = 20; group.layer.cornerCurve = .continuous
    group.isLayoutMarginsRelativeArrangement = true
    group.directionalLayoutMargins = .init(top: spacing, leading: 18, bottom: spacing, trailing: 18)
    return group
  }

  static func label(_ text: String, style: UIFont.TextStyle, color: UIColor = OsuTheme.muted) -> UILabel {
    let label = UILabel()
    label.text = text; label.numberOfLines = 0; label.textColor = color
    label.font = .preferredFont(forTextStyle: style)
    label.adjustsFontForContentSizeCategory = true
    return label
  }
  static func sheet(_ picker: LanguagePicker) -> UINavigationController {
    let sheet = UINavigationController(rootViewController: picker)
    sheet.modalPresentationStyle = .pageSheet
    sheet.sheetPresentationController?.detents = [.large()]
    sheet.sheetPresentationController?.prefersGrabberVisible = true
    localize(sheet.view)
    return sheet
  }

  static func label(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular) -> UILabel {
    let l = UILabel(); l.text = text; l.numberOfLines = 0
    l.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: size, weight: weight)); l.adjustsFontForContentSizeCategory = true
    return l
  }
  static func configureChoice(_ b: UIButton, language: Bool = false) {
    var c = UIButton.Configuration.plain()
    c.titleLineBreakMode = .byWordWrapping; c.subtitleLineBreakMode = .byWordWrapping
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
    let touchHeight = b.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.touchHeight)
    touchHeight.priority = .init(999); touchHeight.isActive = true
  }
  static func button(_ title: String, target: AnyObject, action: Selector) -> UIButton {
    let b = UIButton(type: .system); configureChoice(b); b.showsMenuAsPrimaryAction = false; b.configuration?.image = nil
    b.configuration?.title = title; b.addTarget(target, action: action, for: .touchUpInside); return b
  }
}
