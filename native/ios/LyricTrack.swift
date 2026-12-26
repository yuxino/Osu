import Foundation

/// Two visible lines and bounded retired IDs; never writes subtitle text to disk.
struct LyricTrack {
  struct Line: Equatable {
    let id: String
    var text: String
    var final: Bool
    var stream: String? = nil
  }
  private(set) var current: Line?
  private(set) var previous: Line?
  private var retired: [String] = []

  // Port of Mimi's overlayModel.ts visibility rules. An unstamped pair
  // keeps the legacy live preview. Never stack lines with different owners.
  func original(for translation: Line) -> String? {
    let source = current?.id == translation.id ? current : previous
    guard let source, source.id == translation.id, source.stream == translation.stream,
          source.text != translation.text else { return nil }
    return source.text
  }

  // The next translation can precede its first source event. Once the two
  // source IDs prove the display order, restore it without retaining more text.
  mutating func restoreSourceOrder(_ sources: LyricTrack) -> Bool {
    guard let newer = previous, let older = current,
          !newer.id.isEmpty, !older.id.isEmpty,
          newer.id == sources.current?.id, older.id == sources.previous?.id else { return false }
    current = newer; previous = older
    return true
  }

  @discardableResult mutating func updateTranslation(_ text: String, id: String, final: Bool, sources: LyricTrack, stream: String? = nil) -> Bool {
    // A first-ever response to A can arrive after B already has a translation.
    // Existing previous lines may still receive their own final corrections.
    if !id.isEmpty, id != current?.id, id != previous?.id {
      if sources.retired.contains(id) { return false }
      if id == sources.previous?.id, current?.id == sources.current?.id { return false }
    }
    return update(text, id: id, final: final, stream: stream)
  }

  /// Returns true only when a new utterance replaces the current one.
  @discardableResult mutating func update(_ text: String, id: String, final: Bool, stream: String? = nil) -> Bool {
    let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400))
    guard !text.isEmpty else { return false }
    // Without an upstream ID, show the latest text without inventing a boundary.
    // Keep the connection on each unnumbered line, including one that
    // later moves to previous. A scoped nonempty ID would lock on final.
    if id.isEmpty {
      current = Line(id: "", text: text, final: false, stream: stream)
      previous = nil
      return false
    }
    if current?.id == id {
      guard current?.final != true else { return false }
      current = Line(id: id, text: text, final: final); return false
    }
    if previous?.id == id {
      if previous?.final != true { previous = Line(id: id, text: text, final: final) }
      return false
    }
    guard !retired.contains(id) else { return false }
    if let old = previous { retired.append(old.id); retired = Array(retired.suffix(64)) }
    let advances = current != nil
    previous = current; current = Line(id: id, text: text, final: final)
    return advances
  }
}
