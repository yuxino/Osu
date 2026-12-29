# Development

## Build for iPhone

Use a Mac with Xcode and the iOS 26 SDK, Node.js 22.13+, Ruby with Bundler, and Rust 1.88+ installed through [rustup](https://rustup.rs/). Osu targets iOS 18. The app uses native capture and caption modules, so Expo Go cannot run it.

Install all three Rust targets. The default build produces an arm64 device library and a universal simulator library for Apple silicon and Intel Macs.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
git clone https://github.com/yuxino/osu.git
cd osu
npm ci
bundle install
npm run ios:prebuild
npm run ios:configure
(cd ios && bundle exec pod install)
```

If Expo reports `no xcframeworks found`, look for `filter_map` errors involving `spm.config.json` in the Pod install log. Run `bundle exec ruby -v`. Ruby 2.6 lacks `Enumerable#filter_map` (added in Ruby 2.7), so Expo can miss bundled frameworks and build from source. If affected, select a maintained Ruby release, rerun `bundle install`, then repeat the Pod install step.

`npm run ios:configure` runs `npm run ios:rust` before wiring the Swift sources, both extensions and the Rust libraries into the generated Xcode project. Cargo may need network access on the first run. See [the caption core](native/rust/README.md) for the exact Mimi revision, source files and license.

For a signed install, open `ios/osu.xcworkspace` in Xcode. Select your development team for the app, **MimiBroadcast** (shown as **Osu Audio**) and **OsuSubtitles**. If your team needs a different app identifier, change it on the host and rerun `npm run ios:configure` to derive the extension identifiers. Leave `CODE_SIGNING_ALLOWED` unset so each target keeps its own signing policy.

Connect your iPhone and run `npm run ios:device` from the repository root. The Release build includes JavaScript and runs without a development server. Apple translation requires iOS 26 and installed language packs. Earlier systems can use supported on-device recognition alone or one of the [three cloud services](README.md#choose-a-service).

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

- `native/ios/` is the maintained native source. `ios/` is generated and ignored. Rerun `npm run ios:configure` after prebuild, after changes to Swift or Rust sources or the portrait, and after changing the host bundle ID in Xcode. For a Rust-only edit after initial configuration, `npm run ios:rust -- device` or `npm run ios:rust -- simulator` rebuilds just the libraries for that platform.
- Always use `npm run ios:prebuild`, which passes `--no-clean`. Expo 57 otherwise clears the native directory and its build caches.
- `.build/` holds reusable build output and exported diagnostics outside the generated directory.
- `native/fixtures/` contains test apps excluded from Osu builds.

## Optional pnpm checks

For TypeScript and localization checks, use pnpm 12.31.0 in a separate checkout on a Mac with APFS. Start without an existing `node_modules` directory. Set `OSU_PNPM_STORE` to a dedicated store on the same volume, separate from your usual store.

```sh
pnpm install --frozen-lockfile --strict-peer-dependencies --ignore-scripts --config.node-linker=hoisted --package-import-method=clone --store-dir "${OSU_PNPM_STORE:?Set OSU_PNPM_STORE first}"
pnpm --config.store-dir="$OSU_PNPM_STORE" --config.node-linker=hoisted --config.package-import-method=clone --config.offline=true run typecheck
python3 -B scripts/test-locales.py
```

The type check repeats the store and layout settings because pnpm checks installed dependencies before running a script. For offline checks, add `--offline` to the install command once the dedicated store has all the required packages.

Keep the npm checkout for iPhone builds and personal IPA packaging. Switching package managers in an existing checkout can invalidate the dependency paths recorded by CocoaPods. When updating dependencies, keep both lockfiles in sync.

## Checks

After initial setup, run the host checks from the repository root. The IPA and simulator checks require Python 3.

```sh
npm run typecheck
scripts/test-native.sh
python3 -B scripts/test-locales.py
cargo test --manifest-path native/rust/Cargo.toml --offline --locked
native/rust/test-bridge.sh
python3 -B scripts/test-ipa.py
bundle exec ruby -c scripts/configure-ios-prototype.rb
git diff --check
```

Edit interface copy in `native/locales/<language>.json`. Keep the key set, numbered placeholders and intentional line breaks in sync. After `npm run ios:configure`, pass a built `.app` or unsigned `.ipa` to `python3 -B scripts/test-locales.py` to check the compiled tables in all three bundles and the speech permission string. The app language override stays in the host. Extensions and iOS permission dialogs use system localization. Speech and caption choices belong to the selected service.

The Swift checks exercise capture state, audio queues and Alibaba pairing. The Rust tests cover OpenAI alignment, Gemini turn boundaries and Apple revisions. The bridge test links the production Swift wrapper to a macOS build of the Rust library and exercises all three paths with synthetic text.

### Simulator checks

After `npm run ios:configure`, generate the separate harness. Replace `YOUR_SIMULATOR_UDID` with the ID of a booted iPhone simulator.

```sh
bundle exec ruby scripts/configure-simulator-harness.rb
xcrun simctl list devices available
SIM_DEVICE=YOUR_SIMULATOR_UDID
scripts/test-simulator.sh "$SIM_DEVICE" --verify-providers
scripts/test-simulator.sh "$SIM_DEVICE" --verify-apple-captions
scripts/test-simulator.sh "$SIM_DEVICE" --verify-interactions 45
```

| Check | Coverage |
| --- | --- |
| `--verify-providers` | OpenAI and Gemini request headers, audio framing, transcript events, Rust pairing, late fragments and session shutdown with in-memory sockets |
| `--verify-apple-captions` | Sentence boundaries, partial revisions, late translations, a bounded queue and visible pairs using authored text |
| `--verify-interactions` | UIKit actions, offline preview, preferences and per-service credential editing with disposable in-memory keys |
| `--verify-cloud` | Alibaba client and pairing with a simulated socket and temporary simulator Keychain entries |
| `--verify-transport` | Local TCP transport with known PCM samples |

Each run requires a fresh `Documents/simulator-test.json` in the harness container. These checks use no paid provider requests. They cannot establish model access, translation quality, on-device language availability, ReplayKit capture or long-running background behavior. The Alibaba sample test in the app’s Settings **does** send fixed synthetic speech to the provider and can incur charges.

See [language support and diagnostics](docs/languages-and-diagnostics.md), [the Alibaba guide](docs/alibaba.md) and the [September 2026 device record](docs/acceptance/2026-09-19.md). The [initial prototype notes](docs/iphone-prototype.md) and earlier device results describe those builds only.
