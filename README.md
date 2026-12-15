# speakEZ

Hold a key, talk, let go.
Your words appear in the text box as you say them, and the moment you let go they are cleaned up into the text you meant.

![Words appearing in a message box as they are spoken, then cleaned up when the key is released](Assets/type-as-you-speak.gif)

Said: "Hey team, quick update on the launch. The new build is ready for testing, and I'll send the release notes on Thursday, no wait, Friday morning."
On release, the cleanup turns "on Thursday. No wait, Friday morning" into "on Friday morning".

The point of this app is the cleanup, not just the transcription.
A few real dictations:

| You say | speakEZ types |
| --- | --- |
| Yeah, I um so I was thinking about getting back to them later. | Yeah, I was thinking about getting back to them later. |
| Why do we need like a cloud provider like AWS and Cloudflare? | Why do we need a cloud provider like AWS and Cloudflare? |
| I think it is. Wait, delete that. It might be working. | It might be working. |

Everything runs on your Mac.
No account, no subscription, no telemetry, and nothing is ever uploaded.

## Install

```sh
brew install --cask axelvandenheuvel/tap/speakez
```

That installs a signed and notarized build.
If you would rather compile it yourself:

```sh
curl -fsSL https://raw.githubusercontent.com/AxelVandenHeuvel/speak-ez/main/install.sh | sh
```

The script builds from source (about 2 minutes, needs the Xcode Command Line Tools and offers to install them) and puts speakEZ.app in /Applications.
No Gatekeeper warnings either way; the source route just means you are not trusting a prebuilt binary.

On first launch you grant three permissions (Microphone, Input Monitoring, Accessibility), hit "Relaunch speakEZ" in the menu so macOS applies them, and let the speech model download once (~1 GB).

## How it works

Speech-to-text is NVIDIA's Parakeet v3 running on the Neural Engine, via [FluidAudio](https://github.com/FluidInference/FluidAudio).
It transcribes at roughly 50x real time on Apple Silicon: a normal dictation lands well under a second after you release the key, and even a full five-minute recording takes only a few seconds.

Cleanup has three levels, switchable from the menu bar:

- **Off**: you get the raw transcript.
- **Basic**: deterministic rules strip "um"/"uh" and stutters ("the the"), fix the punctuation seams, and apply your vocabulary. Adds zero latency.
- **AI**: Basic, then Apple's on-device foundation model fixes grammar and phrasing. This is the model that ships with Apple Intelligence, so there is nothing extra to download or configure. Needs macOS 26; otherwise it quietly falls back to Basic.

The refiner is told to clean, not rewrite.
If the model is slow or returns something that is not recognizably your sentence, you get the rules-based result instead.

Both levels understand spoken self-correction, so you can fix a slip without touching the keyboard:

- "Send it Monday. Scratch that. Send it Tuesday." types "Send it Tuesday."
- "I think we should ship. Actually, delete that last sentence. Let's wait." types "Let's wait."
- "Delete the last word" and "delete the last two words" remove just those words.
- "Meet at five, no wait, six" types "Meet at six." Basic handles swaps of like-for-like values (numbers, days, months); AI also handles open-ended ones like "send it to Anna, I mean Maria".

Corrections can also reach back into the text already in the box (see [Type as you speak](#type-as-you-speak)), and ordinary sentences like "there was no wait at the clinic" are left alone.
Turn it off with "Apply Spoken Corrections" under Cleanup Includes.

## Type as you speak

Your words are typed into the text box as you say them, like macOS Dictation, so the box grows and wraps exactly as it will with the final text.
Words are corrected in place as the transcription firms up, and when you let go the text becomes the final transcript of the whole recording.
Turn it off with "Type as You Speak" in the menu to have the text appear only when you let go.

The live text uses the same speech model, so it costs nothing extra to download.
It only transcribes while you are speaking: whenever you pause, what you said so far is locked in, so the text stays put while you think and only your newest words are re-transcribed, no matter how long you talk.
Line breaks are never typed (Return would send a chat message); they arrive with the final text.
If you cancel (Esc) or nothing was heard, the typed text is removed again.

Each dictation continues the text already in the box: it gets a space after the previous one, and no sentence-start capital when it continues an unfinished sentence.
Spoken corrections apply live and can reach back into what is already there: start a new dictation with "Wait, scratch that." and the last sentence before the cursor disappears.

![A new dictation starting with "Wait, scratch that" removes the previous sentence from the box](Assets/scratch-that.gif)

Said, with "I'll call the vendor tomorrow afternoon." already in the box: "Wait, scratch that. I'll email them tonight instead."

When you let go, only the words that changed are rewritten, so the cleanup of a long dictation never retypes the whole thing.

Before every edit, speakEZ checks through Accessibility that the same text box still has focus and still shows what it expects before the cursor.
If you click elsewhere or edit the text yourself mid-dictation, it stops touching the box and the final text is pasted at your cursor instead.

## Vocabulary

Speech models mangle jargon.
Mine kept hearing "tea mux" for tmux, which is why this exists.

Menu bar -> "Add Vocabulary Term…", type the real spelling and optionally the mishearings:

- term: `tmux`, sound-alikes: `tea mux, teemux`
- term: `PostgreSQL`, sound-alikes: `postgres sequel`

Terms are also matched fuzzily (one edit away, same first letter), so "herder" becomes "herdr" without an alias.
Matching is deliberately conservative so ordinary words never get turned into your jargon.
It is all stored as plain JSON in `~/Library/Application Support/speakEZ/` if you would rather edit the file.

## Trigger key

Default is holding Right Option.
Held alone it triggers nothing in macOS, and if you press another key while holding it, the recording cancels and your shortcut goes through, so it cannot eat your keybinds.

You can change it in the menu: presets, or press any key or two-key combo (like ⌃S) after clicking "Set Custom Trigger Key…".
There is also a tap-to-toggle mode if you would rather not hold the key while talking.
Esc cancels a recording, and recordings cap at five minutes.

## Scripting

Anything that can open a URL can drive dictation, so you can wire it into Raycast, Apple Shortcuts, Keyboard Maestro, a Stream Deck button, or a foot pedal:

```sh
open "speakez://toggle"   # start recording; stop and insert if already recording
open "speakez://start"
open "speakez://stop"
open "speakez://cancel"
```

The binary also takes the same commands as flags (`/Applications/speakEZ.app/Contents/MacOS/speakEZ --toggle`).
Recordings started this way behave like tap-to-toggle: end them with another command, the trigger key in toggle mode, or Esc.

## Compared to similar projects

[OpenSuperWhisper](https://github.com/Starmel/OpenSuperWhisper), [VoiceInk](https://github.com/Beingpax/VoiceInk), and [Handy](https://github.com/cjpais/Handy) are all good local transcription apps, and some do things this one does not: more engines, more languages, transcribing audio files.

The difference here is the output.
Those tools give you what you said; this one gives you what you meant to type, and the AI pass uses the model already on your Mac instead of asking you to set up ollama or an API key.
If you want a transcription tool, use one of those.
If you want dictation that does not need manual cleanup afterwards, that is this.

## Roadmap

Things I am planning to build, roughly in order.
Open an issue if one of these matters to you; it helps me prioritize.

- [x] Dictation history in the menu bar: see what was heard vs what was typed, copy either
- [x] Granular cleanup toggles: fillers, stutters, vocabulary, capitalization, and spoken corrections as independent switches
- [x] URL scheme and CLI (`speakez://toggle`) for Raycast, Keyboard Maestro, and scripts
- [x] Type as you speak: words appear in the text box while you talk, revised in place, and the box grows like it does for typed text
- [x] Spoken self-correction: "meet at five, no wait, six" comes out as "Meet at six."
- [x] Self-correction across dictations: "scratch that" at the start of a new recording deletes the previous dictation's last sentence
- [ ] Per-app tone profiles: casual in Slack, formal in Mail, technical terms preserved in terminals and editors
- [ ] Keyword boosting: feed your vocabulary into the speech model itself for better jargon recognition
- [ ] Local context awareness: cleanup can see a few hundred characters around your cursor so on-screen names and terms are spelled right; stays on-device like everything else

## Requirements

- Apple Silicon Mac, macOS 14 or later.
- AI cleanup needs macOS 26 with Apple Intelligence enabled.
- Xcode Command Line Tools to build (no Xcode needed).

## Development

```sh
./Scripts/test.sh          # unit tests, no models or permissions needed
./Scripts/integration.sh   # real speech pipeline against a fixture recording
./Scripts/bundle.sh        # build speakEZ.app into build/
```

To check type as you speak without a microphone, focus a text field within 3 seconds of running:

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

MIT. See NOTICE for model and library attributions.
