import UIKit

/// Authored text only. The real caption view and its last line stay intact
/// while this second, inline-only view is visible. Never prime audio or PiP.
@MainActor final class CaptionExample {
  let picture = SubtitlePicture()
  private var timer: Timer?
  private var index = 0
  private let lines = [
    ("次は、海の見える駅です。", "下一站，能看见海。"),
    ("右側の窓を見てください。", "请看右边的车窗。"),
    ("あの白い灯台、見える？", "看见那座白色灯塔了吗？"),
    ("ここで降りて、少し歩こう。", "在这里下车，走走吧。")
  ]
  var playing: Bool { timer != nil }

  func play(showsOriginal: Bool, size: CaptionSize) {
    guard !playing else { return }
    picture.resetLyrics(original: "", translated: "")
    picture.showsOriginal = showsOriginal
    picture.captionSize = size
    index = 0
    advance()
    let timer = Timer(timeInterval: 3.5, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      MainActor.assumeIsolated { self.advance() } // Scheduled only on RunLoop.main.
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func stop() {
    timer?.invalidate(); timer = nil
    picture.resetLyrics(original: "", translated: "")
  }

  private func advance() {
    let line = lines[index % lines.count]
    let id = String(index)
    picture.updateOriginal(line.0, id: id, final: true)
    picture.updateTranslation(line.1, id: id, final: true)
    index += 1
  }
}
