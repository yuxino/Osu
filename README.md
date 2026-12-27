<div align="center">
  <a href="assets/brand/osu-portrait.png"><img src="https://cdn.jsdelivr.net/gh/yuxino/Osu@1e3335971d36bd3ecf44c00faa699f2c6310c8f6/assets/brand/osu-web.png" width="96" height="96" alt="Osu portrait"></a>
  <h1>Osu</h1>
  <p>Floating translated subtitles for iPhone.</p>
  <p>
    <strong>English</strong> · <a href="README_ZH.md">简体中文</a>
    · <a href="https://osu-web.yuxino.cn/en.html">Website</a>
    · <a href="#install-from-source">Install</a>
  </p>
</div>

Keep watching in your video app. Osu turns its audio into captions in a floating Picture in Picture window. Choose Apple on-device processing or connect your own Alibaba Cloud, OpenAI or Gemini account.

**iPhone · iOS 18+ · Source preview**

<img src="docs/media/caption-style.png" width="640" alt="Osu showing a Chinese translation and the original Japanese line">

## Try the captions

Tap **播放示例** on the home screen. Tap the sample to pause or resume, and swipe left or right to change lines. Try the three text sizes and toggle **显示原文** to see the original below the translation. The sample uses built-in text and needs no key, audio capture or network connection.

The sample starts with Japanese dialogue and Chinese captions. It includes 14 language and script options. Select French, for example, to preview French captions. If the selected pair is missing, the preview labels the example as Japanese with Chinese captions or Japanese only. Your language settings stay intact.

## Choose a service

| Service | Spoken language | Captions in this build | What you need |
| --- | --- | --- | --- |
| Alibaba Cloud · default | Automatic or Chinese, English, Japanese or Korean | Simplified Chinese, English or Japanese | Beijing Model Studio API key |
| Apple | Choose a supported language on your iPhone | Original speech on iOS 18+, local translation on iOS 26+ | On-device recognition and, for translation, the language packs |
| OpenAI | Automatic | 13 target languages including Korean, French and Spanish | OpenAI Platform API key |
| Gemini | Automatic | 78 target options including Simplified and Traditional Chinese | Google AI Studio API key |

Search the language list by name or code, such as `ja`. Osu remembers each service’s choices separately. Cloud access depends on your account and the selected model.

## Start and stop

1. Choose the service and caption language. For Apple, select the spoken language and allow speech recognition. For cloud translation, add the selected service’s API key.
2. Close iPhone Mirroring. Tap **开始听**, choose **Osu Audio** in the system panel and confirm **开始广播**. Return to the original app and play your video. Some protected content blocks audio capture.
3. To end capture, return to Osu and tap **停止**. Another video window can temporarily replace the captions while capture and cloud charges continue.

## Privacy

Apple mode keeps audio on the device. Preparing language packs may require a download. Cloud modes send app audio to the selected provider after the broadcast connects and can incur charges. The separate Alibaba Cloud test in Settings sends synthetic speech and can also incur charges.

Osu discards video and microphone samples and saves no recording or caption history. Each cloud key has a separate entry in the device’s Keychain. Saving a key makes no network request.

## Install from source

[Build from source](CONTRIBUTING.md) on a Mac with Xcode, Node.js, Ruby and Rust. You can also [build an unsigned IPA for personal testing](CONTRIBUTING.md#build-an-unsigned-ipa-for-personal-testing). The app and both extensions must be provisioned and signed before installation.

Osu uses [Mimi’s Rust core](native/rust/README.md) for OpenAI and Gemini transcript alignment and Apple caption revisions. [Alibaba Cloud](docs/alibaba.md) uses a Swift port of Mimi’s sentence pairing logic. See [language support and diagnostics](docs/languages-and-diagnostics.md) and the [retired Dynamic Island experiment](docs/dynamic-island-retirement.md).

[MIT](LICENSE)
