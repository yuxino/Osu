import Foundation

func check(_ condition: Bool, _ name: String) {
  guard condition else { fatalError("FAIL: \(name)") }; print("PASS: \(name)")
}
let root = FileManager.default.temporaryDirectory.appendingPathComponent("mimi-tests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let journal = DiagnosticStore(directory: root.appendingPathComponent("logs"), maxBytes: 1024, fileCount: 3)
journal.begin(source: "ja-JP", target: "zh-Hans")
let session = journal.sessionID
journal.record("speech", "failed", metrics: ["audioFrames": 3, "secret": 55, "peak": .nan], error: NSError(domain: "private-transcript-secret", code: 42, userInfo: [NSLocalizedDescriptionKey: "SECRET_TEXT", "audio": "SECRET_AUDIO"]))
let report = journal.report()
check(!report.contains("SECRET") && !report.contains("private-transcript") && !report.contains("secret"), "error descriptions and unknown fields are not logged")
check(report.contains("42") && report.contains("timestamp") && report.contains(session), "error code, time and session identity survive")
journal.snapshot(running: true, pip: true, metrics: ["audioFrames": 3])
check(journal.previousWasRunning(), "unfinished session detected")
let reopened = DiagnosticStore(directory: root.appendingPathComponent("logs"), maxBytes: 1024, fileCount: 3)
check(reopened.previousWasRunning() && reopened.sessionID == session, "relaunch recovers the interrupted session identity")
journal.snapshot(running: false, pip: false, metrics: [:])
check(!journal.previousWasRunning(), "stopped snapshot replaces active state")
journal.begin(source: "en-US", target: "none")
check(journal.sessionID != session, "new sessions have distinct IDs")
for i in 0..<100 { journal.record("session", "counters", metrics: ["audioFrames": Double(i)]) }
let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("logs"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
check(files.count <= 3, "bounded journal file count")
for url in files {
  let data = try Data(contentsOf: url); check(data.count <= 1024, "bounded journal size")
  for line in String(decoding: data, as: UTF8.self).split(separator: "\n") { _ = try JSONSerialization.jsonObject(with: Data(line.utf8)) }
}
let export = try journal.export()
check(try String(contentsOf: export, encoding: .utf8).contains("99"), "export includes most recent counters")
check(!PairReadiness.needsDownload.canStart && !PairReadiness.unsupported.canStart && !PairReadiness.checking.canStart && !PairReadiness.requiresNewerOS.canStart, "unsupported/unprepared pairs cannot start")
let translit = "hi-IN-translit"
let localized = L10n.locale
check(LanguageSelection.display(translit) == localized.localizedString(forIdentifier: translit)
      || LanguageSelection.display(translit) == LanguageSelection.display("hi-IN") + " · " + translit,
      "Speech variants retain either their system name or their base locale and exact identifier")
check(PairReadiness.installed.canStart && PairReadiness.transcriptionOnly.canStart, "ready and explicit original-only modes can start")
check(LanguageSelection.identifier(Locale.Language(identifier: "zh-Hans")) != LanguageSelection.identifier(Locale.Language(identifier: "zh-Hant")), "Chinese script variants remain distinct")
check(LanguageSelection(source: "ja-JP", target: "").targetLanguage == nil, "no implicit auto-target in original-only mode")
var decoder = AudioPacketDecoder(key: "test-key")
func packet(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) + Data([10]) }
let valid = try packet(["key": "test-key", "audio": Data([0, 1, 2, 3]).base64EncodedString(), "dropped": 2])
check(try decoder.append(valid.prefix(5)).isEmpty, "split packet waits for remainder")
let decoded = try decoder.append(valid.dropFirst(5))
check(decoded.count == 1 && decoded[0].audio == Data([0, 1, 2, 3]) && decoded[0].dropped == 2, "chunked PCM and counters decoded intact")
for bad in [try packet(["key": "wrong", "audio": "AAE="]), try packet(["key": "test-key", "audio": "AA=="]), try packet(["key": "test-key", "event": "SECRET_TEXT"]), Data(repeating: 65, count: 65537)] {
  var rejected = false; var parser = AudioPacketDecoder(key: "test-key")
  do { _ = try parser.append(bad) } catch { rejected = true }
  check(rejected, "unauthorized, malformed or oversized packet rejected")
}
print("All native core checks passed.")

check(LanguageSelection.identifier(Locale.Language(identifier: "zh-CN")) == "zh-Hans", "system Chinese locale matches the saved simplified target")

let setup = try JSONSerialization.jsonObject(with: Data(AlibabaProtocol.setup(source: "ja", target: "zh").utf8)) as! [String: Any]
let sessionConfig = setup["session"] as! [String: Any]
check(sessionConfig["sample_rate"] as? Int == 16000 && sessionConfig["modalities"] as? [String] == ["text"], "Mimi cloud session requests 16k text-only output")
check((sessionConfig["input_audio_transcription"] as? [String: Any])?["language"] as? String == "ja", "Japanese cloud source hint matches Mimi")
let auto = try JSONSerialization.jsonObject(with: Data(AlibabaProtocol.setup(source: "auto", target: "zh").utf8)) as! [String: Any]
check(((auto["session"] as? [String: Any])?["input_audio_transcription"] as? [String: Any])?["language"] == nil, "automatic recognition omits language hint")
check(!AlibabaProtocol.valid(source: "ja", target: "ja") && !AlibabaProtocol.valid(source: "unsupported", target: "zh"), "invalid cloud selections rejected")
let draft = try AlibabaProtocol.decode(Data("{\"type\":\"conversation.item.input_audio_transcription.text\",\"item_id\":\"one\",\"text\":\"今日\",\"stash\":\"は\"}".utf8))
check(draft == .source("今日は", "one", false), "cloud drafts replace confirmed text plus stash")
let created = try AlibabaProtocol.decode(packet(["type": "conversation.item.created", "item": ["id": "output-a"], "previous_item_id": "a"]))
check(created == .itemCreated("output-a", previousID: "a"), "nested response item keeps the provider link to the spoken sentence")
for type in ["response.text.text", "response.audio_transcript.text", "response.text.done", "response.audio_transcript.done"] {
  let final = type.hasSuffix(".done")
  let reply = try AlibabaProtocol.decode(packet(["type": type, "item_id": "output-a", "response_id": "request", type == "response.audio_transcript.done" ? "transcript" : "text": "合成", "stash": "。"]))
  check(reply == .translation(final ? "合成" : "合成。", "request", final, itemID: "output-a"), "\(type) distinguishes response IDs from item IDs")
}
do {
  _ = try AlibabaProtocol.decode(packet(["type": "conversation.item.created", "item": ["id": String(repeating: "长", count: 50)]]))
  check(false, "oversized nested ID accepted")
} catch AlibabaProtocol.Failure.oversized { check(true, "nested identifiers use the same UTF-8 size limit") }
check(try AlibabaProtocol.decode(Data("{\"type\":\"error\",\"error\":{\"code\":\"SECRET_KEY\",\"message\":\"SECRET_TRANSCRIPT\"}}".utf8)) == .failure(.service), "cloud error messages and arbitrary codes are discarded")
var audioQueue = BoundedAudioQueue()
audioQueue.append(Data(repeating: 1, count: 32000)); audioQueue.append(Data(repeating: 2, count: 32000))
audioQueue.append(Data(repeating: 3, count: 32000))
check(audioQueue.bytes == 64000, "cloud queue keeps the newest two seconds PCM")
check(audioQueue.next() == Data(repeating: 2, count: 32000), "overflow drops the oldest chunk instead of failing")
check(audioQueue.bytes == 32000, "cloud queue accounts for dequeued audio")
audioQueue.append(Data([0, 1])); check(audioQueue.bytes == 32002, "small chunks append after drops")
audioQueue.clear(); check(audioQueue.bytes == 0 && audioQueue.next() == nil, "stop discards buffered audio")
var preview = CloudPreviewGate()
check(preview.accept(id: "utterance1", final: false) && preview.accept(id: "utterance1", final: true), "cloud draft and final accepted")
check(!preview.accept(id: "utterance1", final: false) && !preview.accept(id: "utterance1", final: true), "late drafts and duplicate finals cannot replace final")
check(preview.accept(id: "utterance2", final: true), "repeated text in a new utterance is not globally suppressed")
print("Alibaba protocol checks passed.")

var capture = CaptureReadiness()
check(capture.state(at: 0) == .idle, "new capture never trusts a previous running snapshot")
capture.start(); check(capture.state(at: 0) == .preparing, "preparing is distinct from capturing")
capture.receiverReady(); check(capture.state(at: 1) == .needsBroadcast, "ready listener still requires user broadcast authorization")
capture.connectionStarted(); check(capture.state(at: 2) == .connecting, "unauthenticated connection is not receiving")
capture.connectionReady(at: 3); check(capture.state(at: 3) == .waitingForAudio, "broadcast connection alone does not imply audio")
capture.audio(peak: 0, at: 4); check(capture.state(at: 4) == .silent, "silent PCM is not confused with missing broadcast")
capture.audio(peak: 0.1, at: 5); check(capture.state(at: 5) == .receiving, "audible PCM marks active reception")
capture.audio(peak: 0, at: 6); check(capture.state(at: 6) == .receiving, "a brief speech pause does not flicker to silence")
capture.audio(peak: 0, at: 10); check(capture.state(at: 10) == .silent, "sustained silence shown after hold period")
capture.heartbeat(at: 16); check(capture.state(at: 16) == .waitingForAudio, "live heartbeat without PCM remains connected")
capture.setPaused(true, at: 17); check(capture.state(at: 17) == .paused, "broadcast pause is explicit")
capture.setPaused(false, at: 18); check(capture.state(at: 18) == .waitingForAudio, "resume does not invent audio")
check(capture.state(at: 25) == .lost, "missing heartbeat expires stale connection")
capture.stop(); check(capture.state(at: 25) == .stopped, "stopped broadcast immediately clears connection")
capture.start(); capture.receiverReady(); check(capture.state(at: 26) == .needsBroadcast, "new session cannot reuse old permission or audio evidence")

var backlog = PCMBacklog(), referencePCM = Data(), deliveredPCM = Data()
// Uneven ReplayKit chunks plus a 400 ms slow consumer; compare every byte, not just counts.
for index in 0..<4000 {
  let chunk = Data((0..<(index % 3 + 1) * 232).map { UInt8(($0 + index) % 256) })
  try backlog.append(chunk); referencePCM.append(chunk)
  if index % 20 == 19 { while let batch = backlog.take() { deliveredPCM.append(batch) } }
}
while let batch = backlog.take() { deliveredPCM.append(batch) }
check(deliveredPCM == referencePCM, "4000 variable audio chunks survive simulated backpressure byte for byte")
try backlog.append(Data(repeating: 1, count: 64000))
do { try backlog.append(Data([2, 3])); check(false, "PCM overflow must throw") } catch {}
check(backlog.count == 64000, "overflow neither corrupts nor silently replaces queued audio")
backlog.clear(); check(backlog.take() == nil, "stopping clears pending PCM")
let delivery = PCMDeliveryBuffer()
let coalesced = PCMDeliveryBuffer()
let firstChunk = Data(repeating: 1, count: 3200), secondChunk = Data(repeating: 2, count: 3200)
check(coalesced.append(firstChunk) == .schedule && coalesced.append(secondChunk) == .buffered &&
      coalesced.next() == firstChunk + secondChunk && coalesced.next() == nil,
      "two 100 ms packets may share one callback without losing or reordering PCM")
var delivered = Data()
var scheduledOnce = true
for index in 0..<60 {
  let result = delivery.append(Data(repeating: UInt8(index), count: 800))
  scheduledOnce = scheduledOnce && (index == 0 ? result == .schedule : result == .buffered)
}
check(scheduledOnce, "main queue gets only one scheduled drain under backpressure")
while let chunk = delivery.next() { delivered.append(chunk) }
check(delivered == (0..<60).reduce(into: Data()) { $0.append(Data(repeating: UInt8($1), count: 800)) }, "busy main thread retains 1.5 seconds in correct order")
check(delivery.append(Data([1, 2])) == .schedule, "drain re-arms after empty queue")
delivery.cancel(); check(delivery.next() == nil && delivery.append(Data([3, 4])) == .closed, "cancel prevents stale-session audio delivery")
let overloaded = PCMDeliveryBuffer(); _ = overloaded.append(Data(repeating: 0, count: 64000))
check(overloaded.append(Data([0, 0])) == .overflow && overloaded.next() == nil, "host overflow is explicit and bounded")
var heartbeatParser = AudioPacketDecoder(key: "test-key")
check(try heartbeatParser.append(packet(["key": "test-key", "event": "heartbeat"]))[0].event == "heartbeat", "broadcast heartbeat needs no audio payload")

let defaultsName = "Osu.Tests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: defaultsName)!
defer { defaults.removePersistentDomain(forName: defaultsName) }
SubtitleDefaults.migrate(defaults)
check(defaults.string(forKey: "mimi.engine") == "alibaba" && defaults.string(forKey: "mimi.alibaba.source") == "auto" &&
      defaults.string(forKey: "mimi.alibaba.target") == "zh" && defaults.bool(forKey: "osu.automaticLanguageDefaultsV1"),
      "fresh install defaults to automatic Alibaba recognition and Chinese subtitles")
defaults.set("ja", forKey: "mimi.alibaba.source"); SubtitleDefaults.migrate(defaults)
check(defaults.string(forKey: "mimi.alibaba.source") == "ja", "deliberate manual override survives subsequent launches")

defaults.removePersistentDomain(forName: defaultsName)
defaults.set("apple", forKey: "mimi.engine"); defaults.set("en-US", forKey: "mimi.source")
defaults.set("", forKey: "mimi.target")
defaults.set("ko", forKey: "mimi.alibaba.source"); defaults.set("ja", forKey: "mimi.alibaba.target")
SubtitleDefaults.migrate(defaults)
check(defaults.string(forKey: "mimi.engine") == "apple" && defaults.string(forKey: "mimi.source") == "en-US" &&
      defaults.string(forKey: "mimi.target") == "", "first upgrade preserves explicit Apple transcription-only mode")
check(defaults.string(forKey: "mimi.alibaba.source") == "ko" && defaults.string(forKey: "mimi.alibaba.target") == "ja",
      "first upgrade preserves the inactive provider's language pair")

defaults.removePersistentDomain(forName: defaultsName)
defaults.set("ja-JP", forKey: "mimi.source"); defaults.set("", forKey: "mimi.target")
SubtitleDefaults.migrate(defaults)
check(defaults.string(forKey: "mimi.engine") == "apple", "early local language choices without an engine stay on device")

defaults.removePersistentDomain(forName: defaultsName)
defaults.set("openai", forKey: "mimi.engine"); defaults.set("ja-JP", forKey: "mimi.source")
defaults.set("en", forKey: "mimi.alibaba.target")
SubtitleDefaults.migrate(defaults)
check(defaults.string(forKey: "mimi.engine") == "openai" && defaults.string(forKey: "mimi.alibaba.target") == "en" &&
      defaults.string(forKey: "mimi.alibaba.source") == "auto", "explicit service wins and only missing language fields get defaults")
check(LanguageSelection(source: "zh-CN", target: "zh-Hans").localSelection.target.isEmpty, "same-language Apple selection becomes original-only instead of unsupported")
check(LanguageSelection(source: "ja-JP", target: "zh-Hans").localSelection.target == "zh-Hans", "different source and target retain translation")
print("Capture, buffering and automatic-language checks passed.")

var lyrics = LyricTrack()
check(!lyrics.update("今天", id: "a", final: false), "first lyric does not animate from a placeholder")
check(!lyrics.update("今天天气很好。", id: "a", final: true) && lyrics.previous == nil, "partial revisions stay on one lyric line")
check(lyrics.update("我们出发吧。", id: "b", final: false) && lyrics.previous?.text == "今天天气很好。", "a new utterance advances the previous line")
check(!lyrics.update("迟到的旧句", id: "a", final: false) && lyrics.current?.id == "b", "late old events cannot replace the current lyric")
lyrics.update("我们出发吧。", id: "b", final: true)
check(lyrics.update("我们出发吧。", id: "c", final: false), "identical words in a different utterance still advance")
check(!lyrics.update("更早的结果", id: "a", final: true) && lyrics.current?.id == "c", "retired utterances cannot roll the display backwards")
lyrics.update(String(repeating: "字幕", count: 1000), id: "c", final: true)
check(lyrics.current?.text.count == 400, "live lyric text stays bounded")
lyrics = LyricTrack()
check(lyrics.current == nil && lyrics.previous == nil, "restart clears previous-session lyric history")
lyrics.update("无编号首句", id: "", final: true)
check(!lyrics.update("无编号后续句", id: "", final: true) && lyrics.current?.text == "无编号后续句", "missing IDs degrade to live text instead of freezing after a final")

// Interleaved DashScope cases adapted from Mimi's live_pair_aligner/tests.rs.
var aligner = LivePairAligner(), sources = LyricTrack(), translations = LyricTrack()
let a = aligner.sourceID("a"), b = aligner.sourceID("b")
aligner.created(itemID: "output-a", previousID: "a")
aligner.created(itemID: "output-b", previousID: "b")
let outputA = aligner.translationID(itemID: "output-a", responseID: "request")!
let outputB = aligner.translationID(itemID: "output-b", responseID: "request")!
check(outputA == a && outputB == b && a != b, "provider item links determine ownership even with a repeated request ID")
var earlySources = LyricTrack(), earlyReplies = LyricTrack()
earlySources.update("First", id: a, final: true)
earlyReplies.updateTranslation("第二", id: outputB, final: true, sources: earlySources)
check(earlySources.original(for: earlyReplies.current!) == nil, "a translation before its source cannot borrow the first line")
earlyReplies.updateTranslation("第一", id: outputA, final: true, sources: earlySources)
earlySources.update("Second", id: b, final: true)
check(earlyReplies.restoreSourceOrder(earlySources) && earlyReplies.current?.text == "第二" && earlyReplies.previous?.text == "第一", "source order repairs reversed delivery even if both translations were final")
sources.update("First", id: a, final: false)
sources.update("Second", id: b, final: false)
translations.updateTranslation("第一", id: outputA, final: false, sources: sources)
check(sources.original(for: translations.current!) == "First", "late translation A never borrows the newer source B")
sources.update("First.", id: a, final: true)
check(sources.original(for: translations.current!) == "First.", "late source A can correct its own visible pair")
translations.updateTranslation("第二", id: outputB, final: true, sources: sources)
translations.updateTranslation("第一。", id: outputA, final: true, sources: sources)
check(translations.current?.text == "第二" && translations.previous?.text == "第一。" && sources.original(for: translations.current!) == "Second", "late final only updates its previous line")
translations = LyricTrack()
translations.updateTranslation("第二", id: outputB, final: true, sources: sources)
check(!translations.updateTranslation("第一", id: outputA, final: true, sources: sources) && translations.current?.text == "第二", "A arriving for the first time cannot roll B back")
sources.update("Third", id: aligner.sourceID("c"), final: true)
check(!translations.updateTranslation("第一", id: outputA, final: true, sources: sources) && translations.current?.text == "第二", "retired sources cannot start a new translation")
sources.update("Fourth", id: aligner.sourceID("d"), final: true)
check(sources.original(for: translations.current!) == nil, "a forgotten source is omitted instead of substituted")
check(aligner.translationID(itemID: "orphan", responseID: "a") == nil, "a known orphan never falls back to the request ID")
check(aligner.translationID(itemID: "", responseID: "a") != a, "legacy response IDs cannot collide with source IDs")
check(aligner.translationID(itemID: "", responseID: "") == "", "unstamped translations retain live replacement")
sources.update("Unstamped", id: "", final: true)
translations.updateTranslation("未编号", id: "", final: true, sources: sources)
check(sources.original(for: translations.current!) == "Unstamped", "unstamped streams retain bilingual captions")
sources.update("未编号", id: "", final: true)
check(sources.original(for: translations.current!) == nil, "identical text is not rendered twice")
var untaggedSource = LyricTrack(), untaggedTarget = LyricTrack()
untaggedSource.update("A", id: "", final: true, stream: "first")
untaggedTarget.updateTranslation("甲", id: "", final: true, sources: untaggedSource, stream: "first")
check(untaggedSource.original(for: untaggedTarget.current!) == "A", "same connection can pair unnumbered lines")
untaggedSource.update("B", id: "", final: true, stream: "second")
check(untaggedSource.original(for: untaggedTarget.current!) == nil, "new unnumbered source never pairs with a stale translation")
untaggedTarget.updateTranslation("乙", id: "", final: true, sources: untaggedSource, stream: "second")
untaggedSource.update("B2", id: "", final: true, stream: "second")
check(untaggedSource.original(for: untaggedTarget.current!) == "B2" && untaggedSource.previous == nil, "unnumbered finals stay replaceable")
untaggedSource.update("C", id: "numbered", final: true)
untaggedTarget.updateTranslation("丙", id: "", final: true, sources: untaggedSource, stream: "third")
check(untaggedSource.original(for: untaggedTarget.current!) == nil, "previous unnumbered line retains its own connection")
for index in 0..<64 { aligner.created(itemID: "item-\(index)", previousID: "s-\(index)") }
check(aligner.translationID(itemID: "output-b", responseID: "") == nil && aligner.translationID(itemID: "item-0", responseID: "") != nil, "the last 64 links survive without storing captions")
aligner = LivePairAligner()
check(aligner.translationID(itemID: "item-0", responseID: "") == nil, "a new connection cannot inherit old ownership")

let islandConfiguration = IslandConfiguration(key: "wire", credential: "test-credential", source: "auto", target: "zh", showsOriginal: true)
let islandData = try JSONEncoder().encode(islandConfiguration)
check(try IslandConfiguration.decode(islandData, key: "wire").showsOriginal, "island handoff preserves the original-text preference")
for invalid in [Data(islandData.dropLast()), try JSONEncoder().encode(IslandConfiguration(key: "wrong", credential: "test-credential", source: "auto", target: "zh", showsOriginal: false)), try JSONEncoder().encode(IslandConfiguration(key: "wire", credential: "test-credential", source: "invalid", target: "zh", showsOriginal: false))] {
  var rejected = false
  do { _ = try IslandConfiguration.decode(invalid, key: "wire") } catch { rejected = true }
  check(rejected, "invalid or unauthenticated island configuration is rejected")
}
let boundedIslandText = islandText(String(repeating: "👩🏽‍💻你好", count: 400))
check(boundedIslandText.utf8.count <= 600 && !boundedIslandText.contains("�"), "island payload bounds multibyte text without corrupting Unicode")

let interfaceCases = [("zh-HK", "zh-Hant"), ("zh-TW", "zh-Hant"), ("zh-SG", "zh-Hans"),
                      ("pt-PT", "pt-BR"), ("th-TH", "th"), ("ar-SA", "ar"), ("fi-FI", "en")]
for (tag, expected) in interfaceCases {
  check(L10n.resolve("system", preferred: [tag]) == expected, "resolve interface language \(tag)")
}
check(L10n.resolve("system", preferred: ["fi-FI", "ko-KR"]) == "ko", "honor second supported system language")
check(L10n.resolve("unsupported", preferred: ["en-US"]) == "en", "ignore unknown interface preference")
check(L10n.resolve("ja", preferred: ["en-US"]) == "ja", "explicit interface preference survives relaunch")
check(L10n.interpolate("{1} {0}", ["App", "{0}"], rtl: false) == "{0} App", "translated parameters are reordered only once")
check(L10n.interpolate("{0}", ["Osu"], rtl: true) == "\u{2068}Osu\u{2069}", "bidirectional interpolation isolates provider names")
