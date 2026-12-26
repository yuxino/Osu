import Foundation
import NaturalLanguage

/// SFSpeech supplies a revised cumulative transcript. Only the last sentence
/// is provisional. A recognizer rotation starts a new sequence of sentences.
final class AppleCaptionStream {
  struct Segment: Equatable {
    let id: Int
    let source: String
    let final: Bool
  }
  private let tokenizer = NLTokenizer(unit: .sentence)
  private let core = MimiCaptionCore(mode: .apple)
  private var nextID = 0
  private var consumed = 0
  private(set) var pending: [Segment] = []
  private(set) var latest: Segment?

  func rotate() {
    // Prevent a long-running task from reusing the previous utterance ID.
    if latest?.final == false { nextID += 1 }
    latest = nil
    consumed = 0
  }

  func receive(_ transcript: String, final: Bool) -> [Segment] {
    let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    tokenizer.string = text
    defer { tokenizer.string = nil }
    let ranges = tokenizer.tokens(for: text.startIndex..<text.endIndex)
    guard ranges.count > consumed else { return [] }
    var changes: [Segment] = []
    for index in consumed..<ranges.count {
      let fragment = text[ranges[index]].trimmingCharacters(in: .whitespacesAndNewlines)
      let complete = final || index + 1 < ranges.count
      let segment = Segment(id: nextID, source: String(fragment.suffix(400)), final: complete)
      if complete { consumed += 1; nextID += 1 }
      guard !fragment.isEmpty, segment != latest else { continue }
      latest = segment
      changes.append(segment)
    }
    return changes
  }

  // One in-flight request in the controller, three confirmed lines and one
  // replaceable preview here. Keep the same final queue depth as Mimi.
  func enqueue(_ changes: [Segment]) {
    for segment in changes {
      if pending.last?.final == false { pending.removeLast() }
      pending.append(segment)
      if pending.count > (segment.final ? 3 : 4) { pending.removeFirst() }
    }
  }
  func take() -> Segment? { pending.isEmpty ? nil : pending.removeFirst() }

  func lines(_ segment: Segment, translation: String? = nil) -> [MimiCaptionCore.Line] {
    core.local(id: String(segment.id), source: segment.source, translation: translation, final: segment.final)
  }
}
