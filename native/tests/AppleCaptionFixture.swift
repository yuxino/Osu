import UIKit

@MainActor enum AppleCaptionFixture {
  static func run() -> (Bool, String) {
    let demo = CaptionExample()
    let preview = SubtitlePicture()
    preview.showsOriginal = true
    for locale in SubtitleEngine.openAI.targets + ["zh_tw"] {
      demo.configure(.init(source: "auto", target: locale), idle: preview)
      guard !demo.isFallback, CaptionExample.dialogue[locale]?.count == 4,
            let first = CaptionExample.dialogue[locale]?.first,
            preview.preview.accessibilityValue?.hasSuffix(first) == true else { return (false, "offline_language_not_applied") }
    }
    demo.configure(.init(source: "ja", target: "ar"), idle: preview)
    guard demo.isFallback, demo.languageLabel == "日中示例" else { return (false, "unlabeled_sample_fallback") }
    let stream = AppleCaptionStream()
    let initial = stream.receive("右側の窓", final: false)
    guard initial.count == 1, let first = initial.first, first.id == 0, !first.final else { return (false,"apple_draft") }
    stream.enqueue(initial)
    let revision = stream.receive("右側の窓を見てください。", final: false)
    stream.enqueue(revision)
    guard stream.pending.count == 1, let revised = stream.take(), revised.id == first.id else { return (false,"apple_draft_queue") }
    let partial = stream.lines(revised, translation: "请看右边的车窗。")
    guard partial.first?.source == revised.source, partial.first?.translation == "请看右边的车窗。" else { return (false,"apple_translation_pair") }
    let incoming = stream.receive("右側の窓を見てください。あの白い灯台、見える？", final: false)
    guard incoming.count == 2, incoming[0].final, incoming[0].id == first.id, incoming[1].id == 1,
          incoming[1].source == "あの白い灯台、見える？" else { return (false,"apple_segmentation") }
    let committed = stream.lines(incoming[0], translation: "请看右边的车窗。")
    let next = stream.lines(incoming[1], translation: "看见灯塔了吗？")
    guard committed.first?.final == true, next.first?.id == "1",
          stream.lines(first, translation: "旧结果").isEmpty else { return (false, "apple_late_translation") }
    let picture = SubtitlePicture()
    picture.showsOriginal = true
    for line in partial + committed + next {
      picture.updateOriginal(line.source!, id: line.id, final: line.final)
      picture.updateTranslation(line.translation!, id: line.id, final: line.final)
    }
    guard picture.preview.accessibilityValue == "あの白い灯台、見える？\n看见灯塔了吗？" else { return (false,"apple_visible_pair") }
    picture.finishPreview()
    guard picture.hasVisibleCaption, picture.translated == "看见灯塔了吗？" else { return (false, "finished_pair_lost") }
    // Recognition can be ahead of rendering while a local translation is pending.
    let held = AppleCaptionStream()
    held.enqueue(held.receive("まだです。", final: true))
    guard held.take() != nil else { return (false, "pending_segment_missing") }
    picture.resetLyrics(original: "等待声音", translated: "等待翻译")
    picture.finishPreview()
    guard !picture.hasVisibleCaption, picture.preview.accessibilityValue?.contains("等待") == false else { return (false, "pending_translation_survived_stop") }
    picture.updateOriginal("まだです。", id: "source-only", final: true)
    picture.finishPreview()
    guard picture.hasVisibleCaption, picture.preview.accessibilityValue == "まだです。" else { return (false, "visible_source_lost") }
    let ending = stream.receive("右側の窓を見てください。あの白い灯台、見える？", final: true)
    guard ending.count == 1, ending.first?.final == true, ending.first?.id == 1 else { return (false,"apple_final") }
    stream.rotate()
    let restart = stream.receive("またね。", final: true)
    guard let source = restart.first, source.id == 2, stream.lines(source).first?.source == "またね。" else { return (false,"apple_restart") }
    let english = AppleCaptionStream()
    let results = english.receive("This is 3.14. It works.", final: true)
    guard results.count == 2, results.first?.source == "This is 3.14." else { return (false,"apple_number_split") }
    for i in 0..<10 { english.rotate(); english.enqueue(english.receive("test \(i).", final: true)) }
    guard english.pending.count == 3, english.pending.last?.source == "test 9." else { return (false,"apple_queue_bound") }
    return (true, "apple_revisions_segmentation_rust_pairs_order_final_restart_and_queue")
  }
}
