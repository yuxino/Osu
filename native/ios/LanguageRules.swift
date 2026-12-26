import Foundation

enum PairReadiness: String {
  case checking, checkFailed, transcriptionOnly, installed, needsDownload, unsupported, requiresNewerOS
  var message: String {
    switch self {
    case .checkFailed: return L10n.text("checkFailed")
    case .checking: return L10n.text("checking")
    case .transcriptionOnly: return L10n.text("originalOnlyHint")
    case .installed: return L10n.text("installed")
    case .needsDownload: return L10n.text("needsDownload")
    case .unsupported: return L10n.text("unsupported")
    case .requiresNewerOS: return L10n.text("needsNewerOS")
    }
  }
  var canStart: Bool { self == .installed || self == .transcriptionOnly }
}

struct LanguageSelection: Equatable {
  var source: String
  var target: String // Empty means explicit transcription only.
  var sourceLanguage: Locale.Language { Locale(identifier: source).language }
  var targetLanguage: Locale.Language? { target.isEmpty ? nil : Locale.Language(identifier: target) }
  var localSelection: LanguageSelection {
    guard let targetLanguage else { return self }
    return Self.identifier(sourceLanguage) == Self.identifier(targetLanguage) ? .init(source: source, target: "") : self
  }
  // Keep script information: zh-Hans and zh-Hant must not collapse to one entry.
  static func identifier(_ language: Locale.Language) -> String {
    if language.languageCode?.identifier == "zh", let script = language.script?.identifier { return "zh-\(script)" }
    return language.minimalIdentifier
  }
  static func pair(_ source: String, _ target: String) -> String {
    L10n.rtl ? "\u{2068}\(source)\u{2069} ← \u{2068}\(target)\u{2069}" : source + " → " + target
  }
  static func display(_ identifier: String) -> String {
    let locale = L10n.locale
    if let name = locale.localizedString(forIdentifier: identifier) { return name }
    // Foundation can name the base locale even when it lacks this Speech variant.
    if identifier.hasSuffix("-translit"),
       let base = locale.localizedString(forIdentifier: String(identifier.dropLast("-translit".count))) {
      return "\(base) · \(identifier)"
    }
    return identifier
  }
}

enum SubtitleDefaults {
  static func migrate(_ defaults: UserDefaults) {
    guard !defaults.bool(forKey: "osu.automaticLanguageDefaultsV1") else { return }
    if defaults.object(forKey: "mimi.engine") == nil {
      // Early versions defaulted to Apple and only saved an engine on switching.
      let usedApple = defaults.object(forKey: "mimi.source") != nil || defaults.object(forKey: "mimi.target") != nil
      defaults.set(usedApple ? "apple" : "alibaba", forKey: "mimi.engine")
    }
    if defaults.object(forKey: "mimi.alibaba.source") == nil { defaults.set("auto", forKey: "mimi.alibaba.source") }
    if defaults.object(forKey: "mimi.alibaba.target") == nil { defaults.set("zh", forKey: "mimi.alibaba.target") }
    defaults.set(true, forKey: "osu.automaticLanguageDefaultsV1")
  }
}
