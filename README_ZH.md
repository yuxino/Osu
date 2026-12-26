<div align="center">
  <img src="assets/brand/osu-web.png" width="96" height="96" alt="Osu 应用图标">
  <h1>Osu</h1>
  <p>iPhone 上的悬浮翻译字幕。</p>
  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
    · <a href="https://osu-web.yuxino.cn/">官网</a>
    · <a href="CONTRIBUTING.md">从源码安装</a>
  </p>
</div>

Osu 将其他 iPhone App 播放的声音识别、翻译成字幕，显示在画中画小窗中。双语字幕配对逻辑移植自 [Mimi](https://github.com/yuxino/Mimi/blob/cb5e69ee6cedaa196bb84611e57f13092b0d4b5a/shared/mimi-core/src/live_pair_aligner.rs)。

**iOS 18+ · 开源 · 使用 Xcode 编译安装。**

<img src="docs/media/caption-style.png" width="640" alt="带有 Osu 头像与字标的字幕样式，当前译文醒目显示">

*离线示例的实际渲染效果，使用标准字号，已打开「显示原文」。*

## 功能

- **先看效果。** 首页点「播放示例」，用日语对白和中文译文试三档字号、切换原文。示例只用本地文字，不收音，也不用填密钥。
- **跟上每一句。** 在阿里云模式下，上一句译文会淡到上方。收到句子关联信息后，即使下一句先开口，屏幕上的原文也会跟当前译文对齐。
- **自动识别语言**：阿里云模式默认自动识别原文语言、翻译成中文，也可手动选择语言。
- **本地或云端**：可选 Apple 本地识别与翻译，或阿里云实时同传。Apple 翻译需要 iOS 26 和支持的语言包，本地识别需手动指定原文语言。

## 灵动岛模式（已下线）

独立灵动岛字幕模式已下线：iOS 要求前台进程才能启动实时活动，收音扩展永远不满足；扩展也无法查到 App 创建的活动。两种失败均经真机确认，详见[下线报告](docs/dynamic-island-retirement.md)。恢复该模式需要引入 APNs 后端服务。

## 从源码安装

Osu 目前以源码形式提供。下载本仓库，在 Mac 上编译，再通过 Xcode 安装到自己的 iPhone。

需要 **Mac、Xcode、Node.js 22.13+、Ruby/Bundler、Apple 签名团队，以及运行 iOS 18 或更新版本的 iPhone**。

```sh
git clone https://github.com/yuxino/osu.git
cd osu
npm ci
bundle install
npm run ios:prebuild
npm run ios:configure
cd ios
bundle exec pod install
cd ..
npm run ios:device
```

首次安装时，用 Xcode 打开 `ios/` 内生成的 `.xcworkspace`。为主 App、**Osu Audio** 广播扩展和 **OsuSubtitles** 小组件扩展选择自己的签名团队，再连接并选择 iPhone。Release 构建会打包 JavaScript，安装后无需一直开着开发服务器。

需要自行签名时，装好 Pods 后在项目根目录运行 `npm run ios:ipa`，生成未签名的真机包。主 App 和两个扩展都需要签名，详见[打包和自签说明](CONTRIBUTING.md#build-an-unsigned-ipa-for-personal-testing)。

## 开始使用

1. [编译安装](CONTRIBUTING.md)后，按提示填写阿里云百炼北京地域 API Key，或在首页选择 Apple 本地模式。
2. 点「开始听」直接打开系统广播面板，选择「Osu Audio」并确认「开始广播」。
3. 切回视频 App。在 Osu 里点「停止」即可结束收音。

视频请留在原 App 内播放。若其他 App 的画中画顶掉了 Osu 的字幕窗，收音和翻译会继续，对方小窗关闭后字幕窗自动恢复。开始广播前需关闭 iPhone 镜像。

## 隐私

Osu 不保存音频和字幕，视频帧与麦克风样本会直接丢弃。Apple 模式在本地处理；阿里云模式会上传 App 音频并产生账户用量，密钥保存在 iOS 钥匙串。

## 开发

使用 React Native、TypeScript 与 iOS 原生收音能力。详见[构建与检查](CONTRIBUTING.md)、[阿里云指南](docs/alibaba.md)和[语言与诊断](docs/languages-and-diagnostics.md)。

[MIT](LICENSE)
