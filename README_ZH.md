<div align="center">
  <a href="assets/brand/osu-portrait.png"><img src="https://cdn.jsdelivr.net/gh/yuxino/Osu@1e3335971d36bd3ecf44c00faa699f2c6310c8f6/assets/brand/osu-web.png" width="96" height="96" alt="Osu 头像"></a>
  <h1>Osu</h1>
  <p>iPhone 上的悬浮翻译字幕。</p>
  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
    · <a href="https://osu-web.yuxino.cn/">官网</a>
    · <a href="#从源码安装">安装</a>
  </p>
</div>

视频留在原来的 App 里播放，Osu 把声音转成字幕，显示在画中画小窗里。可以用 Apple 在手机上处理，也可以接入自己的阿里云、OpenAI 或 Gemini 账户。

**iPhone · iOS 18+ · 源码预览版**

<img src="docs/media/caption-style.png" width="640" alt="Osu 字幕小窗内的中文译文和日语原文">

## 先试试字幕

首页点「播放示例」，轻点字幕暂停或继续，左右滑动换句。试试三档字号，或打开「显示原文」看双语对照。示例只用内置文字，不收音、不联网，也不用填密钥。

默认对白是日语配中文字幕。试读提供 14 种语言和书写形式，选法语就能看到法语字幕。没有对应对白时，预览会标明「日中示例」或「日语示例」，保留你选的语言。

## 选哪个服务

| 服务 | 声音语言 | 这版可选的字幕 | 需要准备 |
| --- | --- | --- | --- |
| 阿里云（默认） | 自动识别，也可指定中、英、日、韩语 | 简体中文、英语、日语 | 阿里云百炼北京地域 API Key |
| Apple 本地 | 手动选择手机支持的语言 | iOS 18 起可只看原文，iOS 26 起可本地翻译 | 本地语音识别资源，翻译另需语言包 |
| OpenAI | 自动识别 | 韩语、法语、西班牙语等 13 种语言 | OpenAI Platform API Key |
| Gemini | 自动识别 | 包括简体中文、繁体中文在内的 78 个选项 | Google AI Studio API Key |

语言列表里可以搜名称或代码，比如「日语」或 `ja`。Osu 会分别记住每种服务的语言设置。云端模型能否使用还取决于账户权限。

## 开始和停止

1. 选好服务和字幕语言。用 Apple 时，选好声音语言并允许语音识别。用云端时，按提示添加对应服务的密钥。
2. 关闭 iPhone 镜像。点「开始听」，在系统面板选择 **Osu Audio**，确认「开始广播」。切回原来的 App 播放视频。部分受保护内容可能无法收音。
3. 结束时回到 Osu 点「停止」。其他视频小窗可能暂时顶掉字幕窗，这时收音和云端计费仍可能继续。

## 隐私

Apple 模式下，音频留在手机里，首次准备语言包可能需要联网下载。云端模式下，广播接通后会把 App 音频发给当前选择的服务商，可能产生费用。设置里的阿里云同传测试会单独发送合成语音，也会产生用量。

Osu 丢弃视频帧和麦克风样本，不保存录音或字幕历史。每个云端服务的密钥分开保存在本机钥匙串，保存密钥时不会发起请求。

## 从源码安装

在 Mac 上准备 Xcode、Node.js、Ruby 和 Rust，按[构建指南](CONTRIBUTING.md)从源码安装。也可以[打包未签名 IPA](CONTRIBUTING.md#build-an-unsigned-ipa-for-personal-testing)供个人测试。安装前要为主 App 和两个扩展分别配置描述文件并签名。

Osu 直接使用 [Mimi 的 Rust 核心](native/rust/README.md)对齐 OpenAI 和 Gemini 的原译文，并处理 Apple 本地字幕的修订与定稿。[阿里云模式](docs/alibaba.md)用 Swift 移植了 Mimi 的句子配对逻辑。另见[语言与诊断](docs/languages-and-diagnostics.md)和[灵动岛模式下线报告](docs/dynamic-island-retirement.md)。

[MIT](LICENSE)
