# Unified installer builds and version management

## 操作入口

| Actions 名称 | 用途 |
| --- | --- |
| `CI · Pull requests` | PR 常规契约检查，不发布 |
| `Build · Installers` | 在 `master` 手动构建 Android、TV、iOS、macOS、Windows、Linux；相关 PR 做 iOS 和仓库内 macOS、Windows 验证，不上传安装包 |
| `Diagnostics · Candidate runtime` | 按需验证候选版启动、覆盖安装和运行 |
| `Release · Review or publish` | 用同一个成功构建的 run ID 先预览，审核后才发布 |

六个构建任务独立运行，任何构建都不会自行创建 Release 或标签。
正式发布仍要求六个构建任务在同一次构建尝试通过。

## 产物在哪里

- 构建暂存：`simple_live_app/build/dist/{android,ios,macos,windows,linux}/`，
  TV 单独在 `simple_live_tv_app/build/dist/android-tv/`。这些目录不入库。
- 下载候选包：打开该次 **Build · Installers** 运行页的 **Artifacts**。发布预览在 **Release · Review or publish** 的 `update-release-review`。
- 下载正式包：[Releases 最新版](https://github.com/Forlooong/dart_simple_live/releases/latest)。更新清单、校验和、许可证、源码包随发行版一起保留；候选包不是发布源。

### 包名

- 候选包：`SimpleLive-1.12.43-b11144-r35.2-android-arm64.apk`（含构建号、运行号和尝试次数，提交 SHA 仍可在运行和清单中核对）。
- 正式包：`SimpleLive-1.12.43-android-arm64.apk`。TV 用 `android-tv`，iOS、macOS 和 Windows 未签名包保留 `unsigned`。
- `update.json`、校验和、已发布版本的文件名和下载链接不改。

## Manual publication and application updates

The separate `Release · Review or publish` workflow accepts a successful
`Build · Installers` run ID from this repository's `master` branch. All six jobs must pass
in the same attempt. It checks the ten installer artifacts against their GitHub
SHA-256 digests and rechecks APK signatures, package IDs, ABI and versions, and the IPA bundle ID and both version fields. Select
`publish: false` first to inspect the review artifact. Select `publish: true` only
after reviewing the packages, licenses and source. Publication creates a draft,
uploads all files, and then makes it the latest release. An existing release/tag
is never overwritten; failed uploads leave a draft for investigation.

For reviewed in-app update details, add UTF-8 plain text to
`docs/release-notes/<release-tag>.txt` in the commit used to build the installers.
The optional headings ## 共通, ## 主应用 and ## TV keep device-specific details
in each application manifest while retaining all details in the release body.
Legacy unsectioned notes still apply to both apps. Commit titles from the release
range can seed the review when the file is missing. For public release, use
publish: true and enter the full candidate SHA in approved_sha after verifying
the candidate runtime checks and the review artifact.

If master has advanced beyond the built commit, keep a branch pointing directly
to that exact source SHA before publishing (for example, `codex/release-<version>`).
GitHub can otherwise reject release creation for historical commits that modify
workflows. Use the verified source SHA, not the current publisher commit; no
additional token permissions are needed.

Published files include `update.json`, installers, the GPL text, a corresponding
source archive, third-party notices and checksums. The source archive is tied to
the built commit. It does not by itself establish complete third-party license
compliance or native dependency source obligations. The maintainer is responsible
for the authorization review; neither the workflow nor a disclaimer grants rights.

Main and TV check this fork's latest published `update.json` after startup, at
most once per day, and provide manual checks from Mine / Settings → Version.
Users can install, postpone or ignore a version. Manual checks bypass the ignored
version. Downloads start only on confirmation, support cancellation and verify
size and SHA-256 before installation. Android/TV match the installed process ABI,
certificate, package ID, SDK and increasing actual versionCode; the system
installer confirms installation. Permission denial opens the source-install
settings; after authorization, check again. No uninstall or data clearing occurs.
Windows opens the downloaded Setup EXE and Linux opens the DEB through the system
handler. Users finish installation and restart the app themselves.
Unreachable GitHub or missing desktop file
handlers are reported during manual checks. No mirror, embedded token, background
download, forced update or telemetry is used.

Existing installations need one manual same-signer update to this implementation
before app-driven updating is available. The first update feed exists only after
manually publishing a newly verified build; HTTP 404 means no update is published,
not a successful latest-version check. Device upgrade/runtime validation remains
required before claiming a tested end-to-end update.

## Version source of truth

The main app's four platforms share `simple_live_app/pubspec.yaml`; TV uses
`simple_live_tv_app/pubspec.yaml`. Installed versions come from these committed
files, never GitHub run counters. Replacing a workflow or rerunning a build cannot
reset the installed version. Artifact filenames additionally include run number,
attempt and short commit SHA so separate attempts remain identifiable.

Before committing installer-affecting changes, run from the repository root:

```sh
python tool/version.py bump main  # main app only
python tool/version.py bump tv    # TV only
python tool/version.py bump both  # core, shared renderer or shared build changes
python tool/version.py check both
```

A bump increases both the semantic patch version and build number, and updates the
single workflow title with both versions. Include the bump in the final
installer-affecting commit of the change. For intentional major/minor releases,
edit the pubspec while increasing its build number, then run `sync main` or
`sync tv`. Commands edit local files; they never commit or push.

The guard covers application files, shared core/packages, build scripts, Actions
and workflow packaging. Top-level name/run-name display-only workflow changes do not force a TV bump for a
main-only change. Documentation-only edits and rebuilds reuse the source version.
Both push and manual builds check history: a failed unversioned change cannot be
bypassed just by manually rebuilding or adding a documentation commit. If source
changes follow a version-only commit, put a fresh bump in the final source commit.
All jobs fetch full history for this check. Version bounds are checked before
building, including Android's maximum versionCode and Windows uint16 components.

## Installer and update contracts

- Android and TV: separate arm32, arm64 and x64 APK downloads. Application IDs stay
  `com.xycz.simple_live` and `com.xycz.simple_live_tv`. Flutter split APKs add ABI
  offsets to the committed build number: arm32 +1000, arm64 +2000 and x64 +4000.
  CI checks actual manifest IDs and version values. Updates must use the same ABI,
  package ID and signing identity with an increased versionCode. Switching ABI is
  not guaranteed to be an upgrade, because offsets differ.
- iOS: unsigned arm64 IPA, retaining bundle ID `com.xycz.simple-live` and sharing
  the main APK source version and base build number. APK versionCodes include ABI
  offsets, which are not used on iOS. The IPA must be signed and provisioned
  separately before installation; the updater only opens the release page.
- Windows: unsigned x64 installer EXE. Inno AppId remains `com.xycz.simplelive` and
  the default per-user path is `%LOCALAPPDATA%\Programs\Simple Live`. Existing
  install locations are reused. CI verifies executable numeric version and a
  repeated install without `/DIR`, file restoration and a data sentinel. This
  checks packaging behavior, not migration from every historic user installation.
  Microsoft Visual C++ 2015–2022 x64 runtime is required.
- Linux: amd64 DEB, package name `simple-live`, app path `/opt/simple-live`. CI
  verifies package version/architecture and runtime libraries. Install with
  `sudo apt install ./SimpleLive-*.deb` on Ubuntu 22.04 or a compatible system
  providing libmpv1. Package upgrades retain the stable package identity.

## Stable signing from the new baseline onward

Android/TV need a persistent signing key before the first new-baseline installer
can be produced. Keep that same key and alias for every later version, and keep a
secure offline backup. CI pins every APK certificate to the public fingerprint in
`tool/signing-baseline.json`. Empty fingerprints or missing signing settings fail; it
never generates a new key or falls back to ephemeral runner debug signing.

Main uses `KEYSTORE_BASE64`, `STORE_PASSWORD`, `KEY_PASSWORD`, `KEY_ALIAS`; TV uses
the matching `TV_` names. Configure credentials only through an explicitly
authorized secure setup. Do not paste keys or passwords into chat, commit them,
or include them in artifacts. This change does not generate keys or modify secrets. See the user-operated
[secure baseline setup guide](signing-baseline-setup.md).

The user has chosen a new update baseline; compatibility with historical
TestSigned installers is outside this baseline. Installing the baseline over an
old app with a different key will still fail. A new key cannot recover that old
update path. Do not automatically uninstall or clear old data. After choosing and
installing the new baseline, subsequent builds must retain its signing identity.
Legacy `ReleaseSigned` names meant configured signing was used, not that every historical
certificate was matched. Verify an actual baseline-to-next-version device update
before claiming end-to-end upgrade success.

## Downloads and evidence

The workflow uploads ten installer files: six APKs, one IPA, one EXE and one DEB. Each is an individual artifact with `archive: false`, retained for 14 days.
No outer ZIPs, source bundles, checksum files or lockfiles are extra downloads.
Summaries contain only the package version and download links. Checksums and
build details remain in the step logs. Native libraries,
ABI/alignment checks and existing main/TV regression tests remain enabled.

See [release gates](release-gates.md) for signing, runtime and real-device upgrade
requirements. A version check and successful compile alone do not prove an
in-place device update or preservation of all user data.

## Local component provenance and replacement gates

Reviewed against repository metadata on 2026-10-18. Versions below describe the
vendored files, not a claim that upstream is current. `unknown` means the local
tree does not establish an exact origin revision or license; a repository-wide
license does not supply missing third-party permission. The component maintainer
listed below owns retaining notices, reviewing the patch and running the gate
before a replacement. These are maintenance responsibilities, not named assignees.

| Component / maintainer | Recorded origin, version and license evidence | Local changes / replacement gate |
| --- | --- | --- |
| QuickJS binding and engine / core native | [`UPSTREAM.md`](../simple_live_core/packages/dart_quickjs/UPSTREAM.md): `xiaoyaocz/dart_quickjs` at `a31682801e209f925cdb90fcf4e379e512b713d2`, package `1.0.0`; README declares MIT. Bundled QuickJS-ng header says `0.11.0`, retains [MIT license](../simple_live_core/packages/dart_quickjs/third_party/quickjs-ng/LICENSE); separate engine commit is **unknown**. | Preserve UTF-8 byte lengths, value ownership/exception cleanup, stack refresh, native deadline, output bounds, controlled UTF-16 regex and iOS libc exclusion. Require core `quickjs_runtime_test.dart`, `native_danmaku_test.dart`, native lifecycle tests and native loading on every packaged ABI. A passing host test alone is insufficient to remove the fork. |
| `native_toolchain_c` / core native build | [pubspec](../simple_live_core/packages/dart_quickjs/packages/native_toolchain_c/pubspec.yaml): `dart-lang/native/pkgs/native_toolchain_c`, `0.17.4`; [BSD-3-Clause text](../simple_live_core/packages/dart_quickjs/packages/native_toolchain_c/LICENSE). Exact upstream commit is **unknown**. | QuickJS `UPSTREAM.md` records Windows Unicode environment paths, direct native-tool argument handling and no environment values in diagnostics. Replacement must preserve these behaviours, build from a Unicode Windows path and pass platform native packaging/load gates; no standalone vendored toolchain test suite is present. |
| `regress` / core native filtering | [`SIMPLE_LIVE_PATCHES.md`](../simple_live_core/packages/danmaku_native/rust/vendor/regress/SIMPLE_LIVE_PATCHES.md): `ridiculousfish/regress` at `771e6c8fa1e472ef86c45b5206b37fa4e4494e25`, Cargo version `0.12.0`; retained [MIT](../simple_live_core/packages/danmaku_native/rust/vendor/regress/LICENSE-MIT) or [Apache-2.0](../simple_live_core/packages/danmaku_native/rust/vendor/regress/LICENSE-APACHE). | Budgeted UCS-2 search reports consumed backtracks and stops new start positions at exhaustion; workspace metadata is adapted for embedding. Require locked Rust tests and Dart/native regex parity, lone-surrogate and shared-budget regressions before replacing this patch. |
| `canvas_danmaku` / App and TV renderer | [`LOCAL_CHANGES.md`](../packages/canvas_danmaku/LOCAL_CHANGES.md) and pubspec: `Predidit/canvas_danmaku` `0.2.7`; retained [MIT license](../packages/canvas_danmaku/LICENSE). Exact upstream commit is **unknown**. | Preserve enabled/foreground gating, no idle periodic work, cancellable cleanup, cleared old messages and controller initialization before callback. Require renderer `test/lifecycle_test.dart` plus App/TV danmaku lifecycle tests. |
| `tars_dart` / core Huya adapter | [README](../simple_live_core/packages/tars_dart/README.md) identifies `brooklet/TarsFlutter`; local package `0.1.0`, retained [BSD-3-Clause license](../simple_live_core/packages/tars_dart/LICENSE). Exact fork commit is **unknown**; the historical `dart_tars_protocol` reference is not this package's provenance. | Dart package/TUP2 changes plus bounded Dio timeouts, cancellation, per-request content length and payload-free logging. Require core `playback_transport_test.dart` and existing Huya native protocol fixtures; review TUP2 wire compatibility separately before replacing the codec. |
| Douyu/Douyin signing scripts / core platform adapters | [`douyu_sign.dart`](../simple_live_core/lib/src/scripts/douyu_sign.dart) embeds a `CryptoJS`-named blob and executes platform-supplied signing code. [`douyin_sign.dart`](../simple_live_core/lib/src/scripts/douyin_sign.dart) embeds A-Bogus/web SDK code, including a learning-only/noncommercial comment. Exact script versions, original commits and complete licensing evidence are **unknown**; do not infer a license from a familiar algorithm name. | Preserve script text while resolving attribution/license evidence before adopting replacement code. Douyu executes in an isolate; Douyin remains synchronous. Both use function arguments, finally-based cleanup, bounded native execution/output; Douyin retries at most eight times. Core `quickjs_runtime_test.dart` covers quoting/Unicode, failure cleanup and deadlines; it does not prove current platform acceptance or script provenance. |
| Huya anticode derivation / core Huya adapter | [`huya_site.dart`](../simple_live_core/lib/src/huya_site.dart) names `iceking2nd/real-url` and `SeaHOH/ykdl`; commented historical code also names `wbt5/real-url`. Exact copied revision and applicable file licenses are **unknown** locally. | Retain source comments and resolve file-level provenance before importing updates. Current `sv`/`sdk_sid` constants remain compatibility assumptions; replacing them needs controlled signature/URL fixtures and an opt-in live contract check, not a guess from a newer repository. |

## Toolchain and dependency pin exit conditions

Pins are changed in a dedicated compatibility change with freshly resolved,
committed lockfiles. The checks below are exit conditions, not claims that a new
toolchain or real-device run has already passed. Keep the old baseline until the
replacement passes; an upstream release number alone is not sufficient evidence.

| Baseline / local evidence | Exit condition |
| --- | --- |
| Flutter `3.38.10` / Dart `3.10.9`: workflow and [native build notes](danmaku-performance.md). | Native build hooks and all six installer jobs pass on the proposed Flutter/Dart pair, with core/renderer/App/TV tests and package identity checks. Record actual SDK/NDK/Xcode versions; do not claim byte-for-byte reproducibility from lockfiles alone. |
| Rust `1.90.0`: [`rust-toolchain.toml`](../simple_live_core/packages/danmaku_native/rust/rust-toolchain.toml), Cargo `rust-version` and locked graph. | Run locked Rust tests/clippy and native load/ABI checks for Android, Apple, Windows and Linux targets; preserve regex budget and FFI ownership contracts. Update toolchain metadata and CI together. |
| Android AGP `8.9.1`, Gradle `8.12`, Kotlin `2.1.0`, CI JDK `17`: both Android projects and workflow. | Migrate as one compatible build set; verify all plugin Gradle configuration, native ABI/16 KiB gates, final APK signing/identity and installed upgrade. Keep orientation, color, notification and playback device checks in the same acceptance evidence. |
| Main `auto_orientation_v2 2.3.6`, `dynamic_color 1.8.1`: [documented AGP 8 incompatibilities](fork-android-build.md). | A candidate must configure/build with the retained AGP 8 stack, or pass the coordinated AGP migration. Verify actual rotation restoration and dynamic theme behaviour before relaxing either exact constraint. |
| Main Workmanager `0.9.0+3`, Android `0.9.0+2`, interface `0.9.1+1`, Apple `0.9.1+2`; notifications `19.5.0`: [background notification contract](selected-room-live-notifications.md). | Review federated Pigeon codecs as a group; test native initialization, a real scheduled background run, notification permission/channel and tap navigation on target devices. Static analysis or a single upgraded Dart package cannot establish codec compatibility. |
| App/TV `flutter_secure_storage 9.2.4`: exact pubspec/lockfile baseline. | Verify candidate toolchain support and credential read/write/delete, legacy migration and failure/restart behaviour on each supported desktop/mobile platform before changing this pin. Keep secrets outside backup exports. |
| Media graph divergence: main locks `media_kit 1.2.6` / `media_kit_video 2.0.1`; TV locks `1.2.2` / `1.3.1`; both use `media_kit_libs_video 1.0.7`. | Unify only after both controllers pass playback recovery/command-queue/lifecycle tests and Android mobile/TV device runs cover rapid room/quality changes, background/resume, network recovery, remote focus and decoder options. This divergence is maintenance cost, not proof of a runtime defect; decoder defaults and lockfiles are not changed merely to align numbers. |

`LiveSite` currently has four production adapters, each explicitly overriding its
existing methods; no production direct construction was found. Making mandatory
methods abstract and declaring optional capabilities remains a gradual contract
improvement. It should accompany adapter/UI contract tests, rather than changing
all test doubles solely to remove currently unused defaults in this repair.
