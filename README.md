<a name="speakez"></a>![speakEZ](Assets/speakEZ.svg)

<p align="center">
  <strong>On-device dictation for Mac.</strong><br>
  Hold <kbd>Right Option</kbd> to type as you talk.
</p>

<p align="center">
  <a href="https://github.com/AxelVandenHeuvel/speak-ez/releases/latest/download/speakEZ.dmg"><strong>Download</strong></a>
  &nbsp;·&nbsp; <a href="https://speakez.live/">Demo</a>
  &nbsp;·&nbsp; <a href="#install">Install</a>
</p>

![Live dictation in a message. The speaker changes Thursday to Friday morning and the draft updates in place.](Assets/type-as-you-speak.gif)

## Install

speakEZ is free and open source.
You’ll need an **Apple silicon Mac running macOS 14 or later**.

[Download the signed and notarized disk image](https://github.com/AxelVandenHeuvel/speak-ez/releases/latest/download/speakEZ.dmg).
Open **speakEZ.dmg**, drag **speakEZ** into Applications, then launch it from there.

If you use Homebrew, run this in Terminal.

```sh
brew install --cask \
axelvandenheuvel/tap/speakez
```

<a name="latest-source"></a>Update with `brew upgrade --cask speakez` or [build from source](.github/CONTRIBUTING.md#build-from-source).

### First dictation

1. In Setup, allow Microphone to record your voice, Input Monitoring to detect the shortcut, and Accessibility to type.
   If you’ve enabled a permission in System Settings and it still appears off, choose **Relaunch speakEZ**.
   If that doesn’t help after a reinstall, choose **Repair access…** and approve the listed permissions again.
2. The speech model downloads once (about 1 GB).
   When the permissions and model are ready, click **Continue**.
3. Hold <kbd>Right Option</kbd> and say “Let’s meet at five, no wait, six.”
   Let go and the practice field should show **Let’s meet at six.**

Practice text stays out of History.
Reopen the walkthrough from **EZ → Setup…** in the menu bar.

### Updates

Choose **EZ → Updates → Check for Updates…** in a downloaded copy of speakEZ.
To opt in to automatic updates, enable **Check Automatically**, then **Install Automatically**.
If you have 0.1.3 or earlier, install the current version once to get the updater.
Local source builds stay under your control and never install updates.

## Type as you speak

Your words appear at the cursor as you speak.
speakEZ checks each word against earlier guesses so the text stays steady when you pause.
With **Refinement → Off**, releasing the key keeps the words on screen and adds only the unfinished ending or punctuation.
If no words appeared yet, speakEZ transcribes the recording after you let go.
With **Basic** or **AI**, it transcribes the whole recording again and cleans up the draft in place.

Say **“scratch that”** to take back a sentence.
If the editor lets speakEZ read the text before the cursor, you can even undo a sentence from a previous dictation.

![“Wait, scratch that. I’ll email them tonight instead.” replaces the sentence about calling the vendor.](Assets/scratch-that.gif)

<details>
<summary>Pausing, cancelling, and recovering text</summary>

- Consecutive dictations get a space between them.
  In editors that hide the cursor position, typing or clicking resets this behavior.
- Press <kbd>Esc</kbd> to cancel and remove the draft while the original field still has focus.
- If speakEZ loses track of the field, it leaves the draft alone.
  To recover the result, select the dictation in **History** and choose **Copy Final Text**.
- Turn off **Type as You Speak** in the menu bar to insert text only after you release the key.

</details>

<details>
<summary>Cleanup and optional Apple Intelligence</summary>

Choose a level under **Refinement** in the menu bar.

- **Off** skips cleanup and dismisses the recording indicator when you release the key.
- **Basic** is the default.
  It removes fillers and stutters, tidies punctuation, applies your vocabulary, and handles corrections to numbers, weekdays, and months.
- **AI** adds grammar fixes, sentence breaks, and corrections like “send it to Anna, I mean Maria.”
  It requires macOS 26 or later with Apple Intelligence enabled.
  If the model is unavailable, takes too long, or drops an important word, speakEZ keeps the Basic result.

You can turn individual rules on or off under **Refinement → Cleanup Includes**.

</details>

<details>
<summary>Names, jargon, and custom vocabulary</summary>

My Mac kept hearing “tea mux” when I said `tmux`.
If that happens to you, open **Vocabulary → Add Term…**.
Enter the spelling you want and add the words you keep getting instead.

</details>

<details>
<summary>Trigger key, Shortcuts, and Raycast</summary>

Choose **Trigger → Set Custom Trigger Key…** to record a different key or shortcut.
Select **Tap to Toggle** for hands-free dictation between taps.
Pressing another key while holding Right Option cancels the recording so your usual shortcuts still work.
Recordings stop after five minutes.

Use these commands from Terminal, a shortcut, or a Stream Deck.

```sh
open "speakez://toggle"
open "speakez://start"
open "speakez://stop"
open "speakez://cancel"
```

The binary at `/Applications/speakEZ.app/Contents/MacOS/speakEZ` also accepts `--toggle`, `--start`, `--stop`, and `--cancel`.
Stopping inserts the result.
Cancelling discards it.

</details>

## Privacy

speakEZ runs NVIDIA Parakeet v3 on your Mac through [FluidAudio](https://github.com/FluidInference/FluidAudio).
Optional AI cleanup runs locally too.
There’s no account, subscription, or telemetry.

**History** saves your last 20 dictations, including the raw transcript and the final text, in `~/Library/Application Support/speakEZ/history.json`.
Choose **History → Clear History** to delete them.

## Contribute

[Report a bug](https://github.com/AxelVandenHeuvel/speak-ez/issues/new) or [build and test speakEZ](.github/CONTRIBUTING.md).
For dictation issues, include the app you were using and a short example with personal details removed.
The [release guide](.github/RELEASING.md) covers the installer, updates, and website.

<details>
<summary>Roadmap</summary>

- Choose a writing style for each app.
- Use custom vocabulary during speech recognition.
- Use nearby text to spell names and technical terms on device.

</details>

[MIT license](LICENSE) · [Credits](NOTICE) · [Release notes](https://github.com/AxelVandenHeuvel/speak-ez/releases)
