import OsuCaptionCore

/// One instance per provider connection or local recognition session.
/// Call on the owning session's serial executor. Rust retains no Swift pointers.
final class MimiCaptionCore {
  enum Mode { case openAI, gemini, apple }
  struct Line: Equatable {
    let id: String
    let source: String?
    let translation: String?
    let final: Bool
  }

  private let session: OpaquePointer
  init(mode: Mode) {
    let value: Int32
    switch mode {
    case .openAI: value = OSU_OPENAI
    case .gemini: value = OSU_GEMINI
    case .apple: value = OSU_APPLE
    }
    guard let session = osu_caption_create(value) else { preconditionFailure("Invalid caption core mode") }
    self.session = session
  }
  deinit { osu_caption_destroy(session) }

  // OpenAI uses audio coverage in milliseconds (UInt64.max when absent).
  // Gemini uses a monotonic receipt clock, including turnComplete and settle.
  func source(_ text: String, elapsedMS: UInt64) -> [Line] {
    apply(OSU_SOURCE, elapsedMS, source: text)
  }
  func translation(_ text: String, elapsedMS: UInt64) -> [Line] {
    apply(OSU_TRANSLATION, elapsedMS, translation: text)
  }
  func turnComplete(elapsedMS: UInt64) -> [Line] { apply(OSU_TURN, elapsedMS) }
  func settle(elapsedMS: UInt64) -> [Line] { apply(OSU_SETTLE, elapsedMS) }
  func finish() -> [Line] { apply(OSU_FINISH, 0) }

  // Pass the exact source snapshot used by a translation. Numeric segment IDs
  // are monotonic, opaque ones follow first observation order.
  func local(id: String, source: String, translation: String?, final: Bool) -> [Line] {
    apply(OSU_LOCAL, 0, id: id, source: source, translation: translation ?? "", final: final)
  }

  private func apply(_ action: Int32, _ elapsed: UInt64, id: String = "", source: String = "",
                     translation: String = "", final: Bool = false) -> [Line] {
    var lines: [Line] = []
    withUnsafeMutablePointer(to: &lines) { output in
      withText(id) { key in
        withText(source) { original in
          withText(translation) { translated in
            let input = OsuCaptionLine(id: key, source: original, translation: translated, is_final: final)
            osu_caption_apply(session, action, elapsed, input, output) { context, row in
              guard let context, let id = decoded(row.id) else { return }
              let line = Line(id: id, source: decoded(row.source), translation: decoded(row.translation), final: row.is_final)
              context.assumingMemoryBound(to: [Line].self).pointee.append(line)
            }
          }
        }
      }
    }
    return lines
  }
}

private func withText(_ text: String, _ body: (OsuText) -> Void) {
  var buffer = text
  buffer.withUTF8 { body(OsuText(bytes: $0.baseAddress, length: $0.count)) }
}

private func decoded(_ text: OsuText) -> String? {
  guard text.length > 0, let bytes = text.bytes else { return nil }
  return String(decoding: UnsafeBufferPointer(start: bytes, count: text.length), as: UTF8.self)
}
