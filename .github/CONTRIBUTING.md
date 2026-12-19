# Contributing to speakEZ

## Report a dictation issue

Include the macOS version, app, cleanup level, and whether **Type as You Speak** was on.
It helps to know whether the problem appeared while you were speaking or after you released the key.

A short example is usually enough.
You can compare the raw transcript and final text in **History**.
Replace private details with fictional ones before sharing an example or adding a test fixture.

## Build from source

Use an Apple Silicon Mac with macOS 14 or later and a Swift 6 toolchain.
The Xcode Command Line Tools are enough for a local build.
For AI cleanup, build with the macOS 26 SDK or later and enable Apple Intelligence on a supported Mac.

To install the latest `main` branch in `/Applications`, review the [installer](../install.sh) and run it in Terminal.
This installs **speakEZ Dev** alongside the downloaded app and replaces any earlier copy of **speakEZ Dev**.
Quit speakEZ before starting the development build so only one app listens for your shortcut.

```sh
curl -fsSL https://raw.githubusercontent.com/AxelVandenHeuvel/speak-ez/main/install.sh | sh
```

## Build and test

To work on your own copy, clone the repository and run these commands from its root.
The app stays in `build/` so you can test without replacing your installed copy.

```sh
./Scripts/test.sh
./Scripts/bundle.sh
open "build/speakEZ Dev.app"
```

Grant access to **speakEZ Dev** separately in System Settings.
Use `speakez-dev://toggle` to test commands with this build.
The unit tests need no microphone, model downloads, or macOS permission grants.
The integration test transcribes a [fixture recording](../Tests/Fixtures/fixture.wav) with the real speech model.
It downloads about 1 GB on the first run.

```sh
./Scripts/integration.sh
```

GitHub Actions runs both test suites and builds the app on pushes to `main` and on pull requests.

## Try live typing without a microphone

Grant the local build Accessibility permission.
Prepare an empty, disposable text field before starting the demo.
The demo sends keystrokes to the focused field and can print its contents.

```sh
clip=Tests/Fixtures/fixture.wav
open -n "build/speakEZ Dev.app" \
  --args --preview-demo "$PWD/$clip"
```

Focus the test field within three seconds of launching the demo.
It plays the fixture through the live preview, waits through five seconds of silence, and applies the final cleanup.
Run through `open` so the demo uses the app’s own Accessibility permission.

You can pass these options to `open` before `--args`.

| Option | Effect |
| --- | --- |
| `--env SPEAKEZ_DEMO_TARGET_PID=1234` | Limit typing to the specified test app process. |
| `--env SPEAKEZ_DEMO_QUIET=1` | Shorten the trailing silence to one second. |
| `--env SPEAKEZ_DEMO_AI=1` | Request the on-device AI cleanup pass. |
| `--env SPEAKEZ_DEMO_HOLD=command` | Simulate a held trigger key using `command` or `option`. |

The [README demos](../README.md#type-as-you-speak) use recordings created with `say` and captured with `screencapture -v`.

## Where to make changes

- [SpeakEzKit](../Sources/SpeakEzKit) contains the dictation state machine, preview logic, vocabulary matching, and cleanup rules.
  Keep this code independent of AppKit and the speech model.
- [SpeakEz](../Sources/SpeakEz) handles audio capture, hotkeys, model inference, the menu bar, and text insertion.
- [SpeakEzKitTests](../Tests/SpeakEzKitTests) covers the pure Swift logic.
  Include a regression test for any change in text handling.

## Installer and update checks

Run `./Scripts/test-updates.sh` to test update settings in a temporary app without network checks.
Local builds have no update feed, so they keep running your own code.
See [Maintaining speakEZ](RELEASING.md) to preview the disk image, edit the site, or publish a release.
