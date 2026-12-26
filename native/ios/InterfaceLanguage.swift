import Foundation

/// The host, broadcast extension and widget have separate UserDefaults containers.
/// Only the host stores an override. The other processes use their own system language.
enum L10n {
  static let preference = "osu.interfaceLanguage"
  static let system = "system"
  static let languages = [
    ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("en", "English"),
    ("ja", "日本語"), ("de", "Deutsch"), ("ko", "한국어"), ("fr", "Français"),
    ("th", "ภาษาไทย"), ("ru", "Русский"), ("es", "Español"), ("pt-BR", "Português (Brasil)"),
    ("it", "Italiano"), ("vi", "Tiếng Việt"), ("id", "Bahasa Indonesia"), ("tr", "Türkçe"),
    ("pl", "Polski"), ("nl", "Nederlands"), ("uk", "Українська"), ("ar", "العربية")
  ]
  static func selection(in defaults: UserDefaults) -> String {
    guard let saved = defaults.string(forKey: preference), languages.contains(where: { $0.0 == saved }) else { return system }
    return saved
  }
  static func resolve(_ selection: String, preferred: [String]) -> String {
    if languages.contains(where: { $0.0 == selection }) { return selection }
    for code in preferred {
      let language = Locale.Language(identifier: code)
      guard let base = language.languageCode?.identifier else { continue }
      if base == "zh" { return language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans" }
      if base == "pt" { return "pt-BR" }
      if languages.contains(where: { $0.0 == base }) { return base }
    }
    return "en"
  }

  private static let bundles = Dictionary(uniqueKeysWithValues: languages.compactMap { code, _ -> (String, Bundle)? in
    let url = Bundle.main.bundleURL.appendingPathComponent(code + ".lproj", isDirectory: true)
    guard let bundle = Bundle(url: url) else { return nil }
    return (code, bundle)
  })
  private static let lock = NSLock()
  private static var current = resolve(selection(in: .standard), preferred: Locale.preferredLanguages)
  static var code: String { lock.withLock { current } }
  static var locale: Locale { Locale(identifier: code) }
  static var rtl: Bool { code == "ar" }
  static var selectedName: String {
    let choice = selection(in: .standard)
    return languages.first(where: { $0.0 == choice })?.1 ?? text("followSystem")
  }
  @MainActor static func select(_ choice: String) {
    guard choice == system || languages.contains(where: { $0.0 == choice }) else { return }
    if choice == system { UserDefaults.standard.removeObject(forKey: preference) }
    else { UserDefaults.standard.set(choice, forKey: preference) }
    let next = resolve(choice, preferred: Locale.preferredLanguages)
    lock.withLock { current = next }
  }

  static func text(_ key: String, _ arguments: CustomStringConvertible...) -> String {
    let language = code
    let value = bundles[language]?.localizedString(forKey: key, value: nil, table: "Osu") ?? key
    let format = value == key
      ? bundles["en"]?.localizedString(forKey: key, value: nil, table: "Osu") ?? key
      : value
    guard !arguments.isEmpty else { return format }
    return interpolate(format, arguments.map(\.description), rtl: language == "ar")
  }
  // Substitutions never become format strings, including a provider or OS error.
  static func interpolate(_ template: String, _ values: [String], rtl: Bool) -> String {
    var output = ""
    var rest = template[...]
    while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
      output += rest[..<open]
      if let index = Int(rest[rest.index(after: open)..<close]), values.indices.contains(index) {
        output += rtl ? "\u{2068}" + values[index] + "\u{2069}" : values[index]
      } else { output += rest[open...close] }
      rest = rest[rest.index(after: close)...]
    }
    return output + rest
  }
}
