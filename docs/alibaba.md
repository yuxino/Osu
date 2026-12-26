# 阿里云实时同传

## 第一次使用

1. 首页选「阿里云」，点「添加阿里云密钥」。使用**阿里云百炼北京地域**的 API Key。已有密钥时，可以在设置里更换或移除。
2. 默认自动识别声音，翻译成简体中文。也可指定中文、英语、日语或韩语作为声音语言。字幕可选简体中文、英语或日语。手动选择时，声音和字幕需要用不同语言。只想看原文时，选 [Apple 本地](languages-and-diagnostics.md#apple-本地模式)。
3. 点「开始听」，在系统广播面板选择 **Osu Audio** 并开始广播。接通后 Osu 会把 App 音频发给阿里云，由你的账户按用量计费。结束时回到 Osu 点「停止」。

## 离线示例和云端测试

首页「播放示例」只展示内置文字。设置里的「测试自动识别」和「测试日语同传」会把合成的日语语音发给阿里云，**需要密钥和网络，会产生用量**。声音语言选「自动识别」或「日语」即可使用对应的测试。连续测试会发送六段语音，每段末尾加一秒静音，随时可点「停止」。

测试收到最终原文、最终译文和服务端结束确认后才报告完成。它只能检查一次合成语音请求是否走完流程，翻译质量、跨 App 收音和长时间后台运行仍需单独验证。

## 字幕与网络中断

Osu 通过北京 DashScope WebSocket 向 `qwen3.5-livetranslate-flash-realtime` 发送 16 kHz 单声道 PCM16。原文和译文通过 `conversation.item.created` 里的 `item.id` 和 `previous_item_id` 配对。只有 `response_id` 时保留译文，避免把下一句原文配到上一句译文上。内容相同时只显示一行。

发送队列保留最近约两秒的音频，拥塞时丢弃更早的数据。传输中断或超时时，如果广播仍保持连接，Osu 最多连续重试三次，重连后重新配对。停止时先关闭收音，再发送排队中的音频与 `session.finish`，等待末句和 `session.finished`，约八秒后超时。立即结束、超时或断网都可能丢失末句。

## 模拟器测试

按[模拟器检查说明](../CONTRIBUTING.md#simulator-checks)配置测试 App，使用同一条 `scripts/test-simulator.sh` 命令切换参数。以下检查都不会连接阿里云。

- `--verify-cloud` 检查模拟器钥匙串、模拟 WebSocket 收发、双语配对和收尾。
- `--verify-sample` 只检查本地合成日语音频。
- `--verify-lifecycle` 检查取消、重启、拥塞恢复和收尾超时。
- `--verify-transport` 检查本地音频传输。

## 早期版本验收

以下结果只适用于当时的版本，不能用来判断当前构建或其他云端服务的真机表现。

2026-09-19 已通过完整 Release 模拟器构建和未签名 iPhone 编译，并在独立 App 界面验证阿里云切换、日语 → 中文及缺密钥时阻止启动。

已通过协议/缓冲/过期事件测试、模拟器钥匙串增改查删、模拟 WebSocket 的生产客户端收发停止流程，以及模拟器日语合成 PCM 生成。真机 build 8 已完成约 4.6 分钟 B 站日语视频收音与翻译。build 9 已验证歌词小窗和真实阿里云合成语音测试，但尚未重跑新版跨 App 长测。各版本的验证范围见 [验收记录](acceptance/2026-09-19.md)。

## 协议来源

- [阿里云客户端事件](https://www.alibabacloud.com/help/en/model-studio/live-translator-client-events)
- [阿里云服务端事件](https://www.alibabacloud.com/help/en/model-studio/live-translator-server-events)
- [Mimi 的双语配对实现](https://github.com/yuxino/Mimi/blob/cb5e69ee6cedaa196bb84611e57f13092b0d4b5a/shared/mimi-core/src/live_pair_aligner.rs)（MIT，Copyright © 2026 yuxino）。
