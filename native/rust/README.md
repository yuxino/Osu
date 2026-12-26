# Osu caption core

Osu links a static Rust library into the iOS client. The [Swift wrapper](../ios/MimiCaptionCore.swift) owns one session per connection or Apple recognition run. The [C interface](include/OsuCaptionCore.h) borrows UTF-8 slices synchronously. A line keeps its ID across draft revisions. Its final pair closes that ID.

- OpenAI sends incremental fragments. Supply audio coverage timestamps in milliseconds or `UInt64.max` for a missing timestamp. The committer can finish a shared interval while retaining a trailing draft under a new ID.
- Gemini sends independent fragments or cumulative extensions. Supply monotonic receipt times. Call `settle` after 2 seconds of quiet, or 500 ms after a turn ends and the last fragment arrives.
- Apple sends cumulative snapshots. Use increasing decimal segment IDs to reject an older segment even if its first result arrives late. Opaque IDs follow observation order. For translation, pass the exact original used for that translation. For recognition alone, pass `nil` for the translation. A source-only final can still accept its matching final translation.

The Rust layer has no network or disk I/O. Mimi's reducer uses a history limit of zero and `NoopArchive`. IDs are limited to 128 UTF-8 bytes, and each text field to 64 KiB. A dropped or interrupted connection must discard its session. Call `finish` only for a graceful end.

## Source

[Vendored Mimi core](vendor/mimi-core) contains three unchanged files from [yuxino/Mimi at 9ac01b9](https://github.com/yuxino/Mimi/tree/9ac01b92908fa3d5e313e7761c188603ee57ddc1/shared/mimi-core/src), used under its [MIT license](vendor/mimi-core/LICENSE).

- `models.rs` supplies subtitle events, snapshots and size limits.
- `openai_transcript_committer.rs` implements OpenAI alignment and Gemini block handling.
- `subtitle_reducer.rs` handles source order, revisions and atomic Apple confirmations.

The local vendor manifest and module list include just these modules and Serde. Upstream tests and benchmarks stay in Mimi. To update, replace the three files together with the corresponding license, update the source revision, and run the checks below.

## Checks on macOS

Run these commands from `native/rust`. A fresh checkout needs `cargo fetch --locked` once to populate the dependency cache.

```sh
cargo fmt --all -- --check
cargo clippy --offline --locked --all-targets -- -D warnings
cargo test --offline --locked
./test-bridge.sh
```

The bridge test compiles the actual Swift wrapper against the host Rust library. Synthetic inputs exercise all three modes without opening a socket or requesting permissions. Use the project's [iOS build script](../../scripts/build-caption-core.sh) for device and simulator libraries.
