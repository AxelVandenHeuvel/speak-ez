# speakEZ

**Free, open-source dictation for Apple Silicon Macs.**
Hold **Right Option**, speak with the cursor in a text field, then release to clean up the result.
Speech recognition and cleanup run on your Mac, with no account, subscription, or telemetry.

![Live dictation in a message. When the speaker corrects Thursday to Friday morning, speakEZ updates the draft in place.](Assets/type-as-you-speak.gif)

> “I'll send the release notes on Thursday, no wait, Friday morning.”

The draft ends up saying **“I'll send the release notes on Friday morning.”**
You can pause to think, change your mind mid-sentence, or keep going in a second dictation.

## Install

Requires an Apple Silicon Mac running macOS 14 or later.

### Latest release

Install the [signed and notarized release](https://github.com/AxelVandenHeuvel/speak-ez/releases/latest) with Homebrew.

```sh
brew install --cask axelvandenheuvel/tap/speakez
```

If you already installed it with Homebrew, run `brew upgrade --cask speakez`.

### Latest source

The demos on this page show the current `main` branch.
For features that haven't reached Homebrew yet, build from source with the [installer](install.sh).

```sh
curl -fsSL https://raw.githubusercontent.com/AxelVandenHeuvel/speak-ez/main/install.sh | sh
```

The script builds speakEZ locally and installs it in `/Applications`.
It offers to install the Xcode Command Line Tools if needed.

### First dictation

1. Allow **Microphone** for recording, **Input Monitoring** for the trigger key, and **Accessibility** for typing into other apps.
2. Click the waveform icon in the menu bar and choose **Relaunch speakEZ** to apply the permissions.
3. Wait for **Speech model: ready** after the one-time download of about 1 GB.
4. Open a blank note, hold **Right Option**, say “Let’s meet at six,” and release.

## How it works

speakEZ uses NVIDIA's Parakeet v3 through [FluidAudio](https://github.com/FluidInference/FluidAudio) for on-device speech recognition.
Choose a cleanup level in the menu bar under **Refinement**.

| Level | What happens on release |
| --- | --- |
| Off | Keeps the raw transcript. |
| Basic (default) | Removes fillers and stutters, tidies punctuation, applies your vocabulary, and handles spoken corrections. |
| AI | Starts with Basic, then uses Apple's on-device model for grammar and sentence breaks. |

AI cleanup requires macOS 26 or later with Apple Intelligence enabled.
If the model is unavailable, takes too long, or drops a meaningful word, speakEZ falls back to the rules-based cleanup.

### Correct yourself as you speak

| You say | speakEZ types |
| --- | --- |
| Meet at five, no wait, six. | Meet at six. |
| I think we should ship. Actually, delete that last sentence. Let's wait. | Let's wait. |
| We need the the new build. | We need the new build. |

Basic handles swaps between numbers, weekdays, and months.
AI can also handle open-ended corrections such as “send it to Anna, I mean Maria.”
You can switch off **Apply Spoken Corrections** under **Cleanup Includes**.

## Type as you speak

Your words are typed into the text box as you say them, like macOS Dictation, so the box grows and wraps exactly as it will with the final text.
The preview waits for the speech model to hear a word twice and keeps the last word back until another word or a pause follows.
Spoken corrections and your cleanup settings can still change the text as you talk.
When you let go, speakEZ transcribes the whole recording again and applies your chosen cleanup level.
Turn it off with "Type as You Speak" in the menu to have the text appear only when you let go.

During a short pause, speakEZ keeps a few seconds of earlier speech for context so you can speak slowly.
Once the last word settles, transcription waits for you to resume.
Live text uses spaces for line breaks to avoid sending a chat message by accident.
Press **Esc** to cancel and remove the preview while the editor still has focus.

Consecutive dictations get a space between them.
In apps that hide the text before the cursor, speakEZ remembers how to join consecutive dictations in the same window until you type or click.

If the editor lets speakEZ read the text before the cursor, you can take back a sentence from an earlier dictation.
In this example, “Wait, scratch that” removes the plan to call the vendor.

![The speaker says “Wait, scratch that. I'll email them tonight instead.” and the last sentence changes.](Assets/scratch-that.gif)

### History and privacy

If speakEZ loses track of the field during cleanup, it leaves the draft alone and saves the final text in **History**.
Choose **Copy Final Text** to recover it.
The last 20 dictations, including the raw and cleaned text, are stored locally in `~/Library/Application Support/speakEZ/history.json`.
Use **History** → **Clear History** to remove them.
speakEZ doesn't send your audio or transcripts to a transcription service.

## Vocabulary

Speech models mangle jargon.
Mine kept hearing "tea mux" for tmux, which is why this exists.

Choose **Add Vocabulary Term…** in the menu bar and enter the spelling you want.
You can add the mishearings as aliases.

| Term | Sound-alikes |
| --- | --- |
| `tmux` | tea mux, teemux |
| `PostgreSQL` | postgres sequel |

speakEZ also matches close spellings with the same first letter.
You can edit the JSON files directly in `~/Library/Application Support/speakEZ/`.

## Trigger key

The default is **Right Option**.
If you press another key while holding it, speakEZ cancels the recording so the shortcut can go through.

Choose a preset or use **Set Custom Trigger Key…** to record a key or a two-key combination such as ⌃S.
Tap-to-toggle mode lets you dictate hands-free between taps.
Esc cancels a recording, and recordings stop after five minutes.

## Scripting

Use the URL scheme to drive dictation from Raycast, Shortcuts, Keyboard Maestro, a Stream Deck, or a foot pedal.

```sh
open "speakez://toggle"   # start recording; stop and insert if already recording
open "speakez://start"
open "speakez://stop"
open "speakez://cancel"
```

The binary also takes the same commands as flags (`/Applications/speakEZ.app/Contents/MacOS/speakEZ --toggle`).
End a recording with a stop command or the trigger key in toggle mode.
Esc cancels it.

## Roadmap

- Per-app tone profiles for messages, email, and technical writing
- Keyword boosting to give the speech model your custom vocabulary
- On-device context for spelling names and terms visible near the cursor

[Open an issue](https://github.com/AxelVandenHeuvel/speak-ez/issues) with a use case or an example that didn't work as expected.

## Development

```sh
./Scripts/test.sh          # unit tests, no models or permissions needed
./Scripts/integration.sh   # real speech pipeline against a fixture recording
./Scripts/bundle.sh        # build speakEZ.app into build/
```

To try the preview without a microphone, run the following command and focus an empty test field within three seconds.

```sh
open -n build/speakEZ.app --args --preview-demo "$PWD/Tests/Fixtures/fixture.wav"
```

It types the recording into the focused field as if spoken, then 5 seconds of silence with the key still held, and finishes with the final text as a real dictation would, printing every transcription pass and every change typed.
Add `--env SPEAKEZ_DEMO_HOLD=command` (or `option`) to hold that key down the whole time like a held trigger key.
Add `--env SPEAKEZ_DEMO_AI=1` to finish with the AI cleanup pass, and `--env SPEAKEZ_DEMO_QUIET=1` to shorten the silence to 1 second.
The GIFs in this README were recorded this way, with recordings made by `say` and the screen captured by `screencapture -v`.
Run it through `open` so it uses the app's own Accessibility permission.

The pure logic (refinement rules, vocabulary matching, state machine) lives in `Sources/SpeakEzKit` with no AppKit or ML imports, so it is all unit-testable.
CI runs the tests and the full pipeline on every push.

## License

[MIT](LICENSE).
See [NOTICE](NOTICE) for model and library attributions.
