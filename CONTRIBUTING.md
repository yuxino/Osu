# Development

## Build for iPhone

Requires macOS, Node.js 22.13+, Xcode, Ruby/Bundler, and an Apple signing team.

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

On the first build, select your development team for the app, broadcast extension, and OsuSubtitles widget extension in Xcode. `ios:device` creates a Release app with JavaScript bundled, so it runs without a development server. The native modules require a standalone app; Expo Go is not supported.

The deployment target is iOS 18. Apple on-device translation requires iOS 26; earlier versions can use supported local speech recognition without translation, or Alibaba mode.

## Build an unsigned IPA for personal testing

Follow the build steps above through `pod install` and return to the repository root. With Python 3 installed, run these commands in place of `npm run ios:device`.

```sh
npm run ios:ipa
npm run ios:verify-ipa -- .build/ipa/Osu-unsigned.ipa
```

The first command builds Release for a generic iOS device, packages only `Payload/osu.app` and prints the SHA-256 digest. It uses an isolated DerivedData directory and leaves device signing settings untouched. Refresh generated files after changing native code or assets as described below.

To repackage that build, use `npm run ios:ipa -- --app .build/ipa/DerivedData/Build/Products/Release-iphoneos/osu.app --output path/to/Osu.ipa`. The IPA build omits Hermes debug data because it otherwise embeds the local build path. If a different build fails this check, rebuild with `npm run ios:ipa`.

The check covers iPhoneOS arm64 binaries, the embedded JavaScript bundle, both extensions, matching identifiers and versions, and common signing artifacts. It runs before replacing the output. A successful check does not establish that a signing tool, installation or broadcast works on a phone.

**An unsigned IPA cannot launch on an iPhone.** For personal testing, Xcode can manage signing when building from source. For an existing IPA, use a signing tool that retains both extensions, provisions the app and extensions for your device under the same team, and [signs nested code before the host](https://developer.apple.com/documentation/xcode/using-the-latest-code-signature-format). If you change the app ID to `org.example.osu`, use `org.example.osu.MimiBroadcast` and `org.example.osu.OsuSubtitles` for the extensions. Changing teams or IDs may require entering the cloud key again.

[Free Xcode Personal Team profiles](https://developer.apple.com/help/account/basics/about-your-developer-account) expire after seven days. Renew provisioning and reinstall as needed. On the iPhone, enable Developer Mode if prompted, close iPhone Mirroring, and confirm **Osu Audio** appears in the broadcast picker. Test with an unprotected clip in another app and verify captions and stopping. Without the broadcast extension, Osu cannot receive app audio.

The current loopback transport uses a build-time value shared by the app and broadcast extension. All copies of one IPA share that value. Review this design before distributing prebuilt binaries publicly.

## Native source and caches

- `native/ios/` is the maintained native source. `ios/` is generated and ignored; rerun `npm run ios:configure` after prebuild, after changes to Swift sources or the portrait, and after changing the host bundle ID in Xcode. This refreshes the host and both extension IDs.
- Always use `npm run ios:prebuild`, which passes `--no-clean`. Expo 57 otherwise clears the native directory and its build caches.
- `.build/` holds reusable build output and exported diagnostics outside the generated directory.
- `native/fixtures/` contains separate test apps, not shipped with Osu.

## Checks

```sh
npm run typecheck
scripts/test-native.sh
python3 -B scripts/test-ipa.py
bundle exec ruby -c scripts/configure-ios-prototype.rb
git diff --check
```

In-app Alibaba sample tests use fixed synthetic Japanese audio and make real, billable provider requests. They do not test audio capture from another app. Simulator checks also cannot establish physical-device language support or background capture.

See the [Alibaba guide](docs/alibaba.md), [diagnostic and simulator checks](docs/languages-and-diagnostics.md), and [current device evidence](docs/acceptance/2026-09-19.md). The [initial prototype notes](docs/iphone-prototype.md) and older Flutter commits are retained as history.
