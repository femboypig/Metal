# Metal

a music player for what you already have.

Metal plays your local music. No account, no streaming catalog, no subscription.

## install

Get the latest IPA from [Releases](https://github.com/femboypig/Metal/releases/latest).

1. Download the `.ipa` from the latest release.
2. Install it through [SideStore](https://sidestore.io/) or another compatible sideloading method.
3. Open Metal and import your music.

The IPA is unsigned and must be signed through your installation method.

Minimum deployment target: **iOS 15.0**. Some features require newer iOS versions.

## build

Requirements:
- macOS
- Xcode 27
- iOS SDK 27

Clone:

```sh
git clone https://github.com/femboypig/Metal.git
cd Metal
```

Build:

```sh
xcodebuild \
  -project Metal.xcodeproj \
  -scheme Metal \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath ./DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  clean build
```

Core ML models and required resources are included in the repository.

GitHub Actions runs tests, verifies module boundaries and packages unsigned IPAs.

```sh
python3 Tests/Architecture/check.py
```

## releases

| build | date | notes |
|---|---|---|
| [261.1](https://github.com/femboypig/Metal/releases/tag/261.1) | 2026-12-04 | Metal 1.0 · second public build |
| [221.1](https://github.com/femboypig/Metal/releases/tag/221.1) | 2026-12-03 | first public build |

Build numbers follow the GitHub Actions run and attempt numbers.

## notes

Metal is a local music player, not a streaming client.

Matching and audio analysis run on-device. Online lyrics require internet access and depend on provider availability.

Audio format support depends on the system decoder. iOS may defer background analysis because of memory, temperature or execution limits.

## license

GNU Affero General Public License v3.0.

See [LICENSE](LICENSE).

---

[releases](https://github.com/femboypig/Metal/releases) · [builds](https://github.com/femboypig/Metal/actions)
