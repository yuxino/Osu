# 阿里云实时同传

## 配置与使用

在首页选择「阿里云同传」，点「添加阿里云密钥」，输入阿里云百炼北京地域 API Key。密钥仅保存到该安装环境的系统钥匙串，不会读取桌面 Mimi 的凭据。可在同一界面移除；模拟器与手机配置互不共享。

开始云端会话意味着将采集到的 App 音频上传给阿里云并产生账户用量。云端数据处理以服务商规则为准；本 App 不落盘音频、字幕、密钥或服务端原始错误消息。默认使用阿里云自动识别原文并翻译成中文，首页始终提示云端上传与计费。Apple 本地模式可在首页选择，但需要手动指定声音语言。

使用固定模型 `qwen3.5-livetranslate-flash-realtime`，北京 DashScope WebSocket，16 kHz 单声道 PCM16，与桌面 Mimi 低延迟方案一致。源语言自动/中/英/日/韩；目标中/英/日。显式相同源与目标不能启动；仅显示原文使用 Apple 模式。

首页「播放示例」使用预先写好的文字，不请求系统广播，也不连接云端。设置里的同传测试会向阿里云发送合成语音并产生用量。

点「开始听」后，在系统面板选择 Osu Audio 并开始广播。广播连接成功后，Osu 才连接云端并开启字幕小窗。另一款 App 的画中画可能占用小窗，收音和计费仍会继续。结束时回到 Osu 点「停止」。

发送队列保留最近约两秒的音频，拥塞时丢弃更早的数据。传输中断或超时时，广播仍在连接的情况下最多重试三次。停止时关闭收音，发送排队中的音频与 `session.finish`，等候最后结果和 `session.finished` 约八秒。立即结束、超时或断网仍可能丢失末句。

原文和译文通过 `conversation.item.created` 中的 `item.id` 和 `previous_item_id` 关联，只保留有限数量的标识。原文与译文相同时仅显示一行。只有 `response_id` 的旧事件保留译文，不按到达先后猜测原文。重连成功后重新配对，字幕不会写入历史记录。

## 模拟器测试

Apple 翻译模型不支持模拟器，因此云端路径绕开了这一限制；ReplayKit 能否采到实际网页声音仍需单独验证。

设置里的「测试自动识别」只生成固定合成日语，内存转换并按实时速度发送；不录麦克风、不采网页，也不向服务传入源语言提示。手动指定日语时按钮为「测试日语同传」。收到最终原文、最终译文及服务结束确认才报告成功，但不自动判断翻译质量。连续测试发送六段合成日语，每段留一秒静音。需要有效密钥及网络，停止按钮可取消测试。

2026-09-19 已通过完整 Release 模拟器构建和未签名 iPhone 编译，并在独立 App 界面验证阿里云切换、日语 → 中文及缺密钥时阻止启动。

已通过协议/缓冲/过期事件测试、模拟器钥匙串增改查删、模拟 WebSocket 的生产客户端收发停止流程，以及模拟器日语合成 PCM 生成。真机 build 8 已完成约 4.6 分钟 B 站日语视频收音与翻译；build 9 已验证歌词小窗和真实阿里云合成语音测试，但尚未重跑新版跨 App 长测。各版本的验证范围见 [验收记录](acceptance/2026-09-19.md)。

```sh
scripts/test-native.sh
bundle exec ruby scripts/configure-simulator-harness.rb
scripts/test-simulator.sh SIMULATOR_UDID --verify-cloud
scripts/test-simulator.sh SIMULATOR_UDID --verify-sample
scripts/test-simulator.sh SIMULATOR_UDID --verify-lifecycle
scripts/test-simulator.sh SIMULATOR_UDID --verify-transport
```

## 协议来源

- [阿里云客户端事件](https://www.alibabacloud.com/help/en/model-studio/live-translator-client-events)
- [阿里云服务端事件](https://www.alibabacloud.com/help/en/model-studio/live-translator-server-events)
- [Mimi 的双语配对实现](https://github.com/yuxino/Mimi/blob/cb5e69ee6cedaa196bb84611e57f13092b0d4b5a/shared/mimi-core/src/live_pair_aligner.rs)（MIT，Copyright © 2026 yuxino）。

当前公开提供源码预览版，尚未通过 TestFlight 或 App Store 发布。[早期版本的真机记录](acceptance/2026-09-19.md)仅适用于当时的构建。自行安装时请为主 App 和两个扩展[配置签名](../CONTRIBUTING.md#build-an-unsigned-ipa-for-personal-testing)。
