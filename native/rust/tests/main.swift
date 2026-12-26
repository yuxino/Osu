// Host smoke test of the real Swift → C → Rust → Swift path. No SDK services.
let stream = MimiCaptionCore(mode: .openAI)
let first = stream.source("Hi 👋", elapsedMS: 400)[0]
let amended = stream.source("!", elapsedMS: 500)[0]
precondition(first.id == amended.id && amended.source == "Hi 👋!")
let pair = stream.translation("你好！", elapsedMS: 500)
precondition(pair.count == 1 && pair[0].final && pair[0].source == "Hi 👋!" && pair[0].translation == "你好！")
precondition(stream.finish().isEmpty)
let next = stream.source("Last", elapsedMS: .max)[0]
precondition(next.id != first.id)
_ = stream.translation("结尾", elapsedMS: .max)
precondition(stream.finish().first?.final == true)

let live = MimiCaptionCore(mode: .gemini)
_ = live.source("この", elapsedMS: 0)
_ = live.source("この駅", elapsedMS: 50)
_ = live.translation("这一站", elapsedMS: 100)
precondition(live.turnComplete(elapsedMS: 200).isEmpty)
precondition(live.settle(elapsedMS: 699).isEmpty)
let late = live.settle(elapsedMS: 700)
precondition(late.count == 1 && late[0].source == "この駅" && late[0].final)

let device = MimiCaptionCore(mode: .apple)
precondition(device.local(id: "8", source: "A\0B", translation: nil, final: false).first?.source == "A\0B")
let finalLine = device.local(id: "8", source: "A\0B", translation: "甲乙", final: true)
precondition(finalLine.count == 1 && finalLine[0].translation == "甲乙")
precondition(device.local(id: "6", source: "outdated", translation: "旧", final: true).isEmpty)
precondition(device.local(id: "9", source: String(repeating: "界", count: 22_000), translation: nil, final: true).isEmpty)
precondition(device.local(id: "9", source: "local", translation: nil, final: true).first?.final == true)
print("PASS Swift/C/Rust bridge for OpenAI, Gemini and Apple")
