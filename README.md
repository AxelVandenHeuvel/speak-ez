<a name="speakez"></a>![speakEZ](Assets/speakEZ.png)

<p align="center">
  <strong>Free, on-device dictation for Mac.</strong><br>
  Hold a key to type as you speak.<br>
  Release it to clean up the draft.
</p>

<p align="center">
  <a href="https://github.com/AxelVandenHeuvel/speak-ez/releases/latest"><strong>Download</strong></a>
  &nbsp;·&nbsp; <a href="#install">Homebrew</a>
  &nbsp;·&nbsp; <a href="#privacy">Privacy</a>
</p>

![A draft updates in place as the speaker changes the day from Thursday to Friday morning.](Assets/type-as-you-speak.gif)

<p align="center">
  “I’ll send the release notes on <del>Thursday, no wait,</del> <strong>Friday morning.</strong>”
</p>

## Install

You’ll need an **Apple Silicon Mac with macOS 14 or later**.
speakEZ is open source, signed with Developer ID, and notarized by Apple.

[Download the latest release](https://github.com/AxelVandenHeuvel/speak-ez/releases/latest), open the ZIP, and drag **speakEZ** into Applications.

If you use **Homebrew**, run these commands in Terminal.

```sh
brew tap axelvandenheuvel/tap
brew install --cask speakez
```

To update, run `brew upgrade --cask speakez`.

<a name="latest-source"></a>
You can also [build from source](.github/CONTRIBUTING.md#build-from-source).

### First dictation

1. Open **speakEZ** from Applications and click the waveform icon in the menu bar.
2. Allow **Microphone** for recording, **Input Monitoring** for the trigger key, and **Accessibility** for typing.
   Choose **Relaunch speakEZ** if the menu offers it.
3. Wait for the speech model to download once (about 1 GB).
   The model status disappears from the menu when it’s ready.
4. Open a blank note, hold <kbd>Right Option</kbd>, and say “Meet at five, no wait, six.”
   Release the key and you should see **Meet at six.**

## Type as you speak

speakEZ types directly into the field you’re using.
It checks words across multiple transcription passes before showing them and keeps a few seconds of context when you pause to think.
When you release the key, speakEZ transcribes the full recording again and updates the draft in place.
Turn off **Type as You Speak** in the menu bar if you prefer to see text only after you release the key.

Say **“scratch that”** to take back a sentence.
If the editor lets speakEZ read the text before the cursor, you can even correct a previous dictation.

![Saying “Wait, scratch that. I’ll email them tonight instead.” replaces the previous sentence about calling the vendor.](Assets/scratch-that.gif)

- **Pause between thoughts.** Consecutive dictations get a space between them.
  In editors that hide the cursor, typing or clicking resets this spacing.
- **Cancel a recording.** Press <kbd>Esc</kbd> to remove the preview while the original field still has focus.
- **Recover a draft.** If speakEZ loses track of the field during cleanup, it leaves the draft alone.
  In **History**, select the dictation and choose **Copy Final Text**.

### Choose how much to clean up

Open **Refinement** in the menu bar to choose a level.

| Level | What changes |
| --- | --- |
| Off | Keeps the raw transcript. |
| Basic (default) | Removes fillers and stutters, tidies punctuation, and applies your vocabulary and spoken corrections. |
| AI | Starts with Basic and uses Apple’s on-device model for grammar and sentence breaks. |

AI cleanup requires macOS 26 or later with Apple Intelligence enabled.
If the model is unavailable, takes too long, or drops an important word, speakEZ keeps the Basic cleanup.

Basic handles corrections to numbers, weekdays, and months.
AI can also handle changes like “send it to Anna, I mean Maria.”
Under **Refinement → Cleanup Includes**, you can switch individual corrections on or off.

## Make it yours

### Trigger key

The default is <kbd>Right Option</kbd>.
Pressing another key while holding it cancels the recording so you can use your usual shortcuts.
Choose **Trigger → Set Custom Trigger Key…** to record a different key or shortcut.
Select **Tap to Toggle** to start and stop with a tap.
Recordings stop after five minutes.

<details>
<summary>Shortcuts, Raycast, and scripts</summary>

Use these commands from Terminal, a shortcut, or a Stream Deck.

```sh
open "speakez://toggle"
open "speakez://start"
open "speakez://stop"
open "speakez://cancel"
```

The app binary at `/Applications/speakEZ.app/Contents/MacOS/speakEZ` also accepts `--toggle`, `--start`, `--stop`, and `--cancel`.
Stopping inserts the result.
Cancelling discards the recording.

</details>

### Vocabulary

My Mac kept hearing “tea mux” when I said `tmux`.
Choose **Vocabulary → Add Term…** and enter the spelling you want, along with any common mishearings.

| Term | Sound-alikes |
| --- | --- |
| `tmux` | tea mux, teemux |
| `PostgreSQL` | postgres sequel |

## Privacy

speakEZ transcribes audio locally with NVIDIA Parakeet v3 through [FluidAudio](https://github.com/FluidInference/FluidAudio).
Optional AI cleanup also runs on the device.
Your audio and transcripts stay on your Mac.
There’s no account, subscription, or telemetry.

**History** keeps your last 20 dictations, including the raw transcript and the final text.
Choose **History → Clear History** to remove them.
The history file lives at `~/Library/Application Support/speakEZ/history.json`.

## Contribute

[Report a bug](https://github.com/AxelVandenHeuvel/speak-ez/issues/new) or [build and test speakEZ](.github/CONTRIBUTING.md).
For dictation issues, include the app you were typing in and a short example with any personal details removed.

### Roadmap

- Choose a writing style for each app.
- Use custom vocabulary during speech recognition.
- Use nearby text to spell names and technical terms on device.

---

[MIT license](LICENSE) · [Credits](NOTICE) · [Release notes](https://github.com/AxelVandenHeuvel/speak-ez/releases)
