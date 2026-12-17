# Maintaining speakEZ

The app, installer, website, and update feed all live in this repository.
Keep editing the Swift sources on your Mac between releases.
Only `publish` distributes a build.

## Day-to-day development

Quit the running copy before testing another one so only one process listens for the shortcut.
From the repository root, run these commands to try an edit.

```sh
./Scripts/bundle.sh debug
open "build/speakEZ Dev.app"
```

The development app stays in `build/` and does not check for updates.
The installed copy in Applications is left alone.
**speakEZ Dev** has its own bundle identifier, permission grants, settings and `speakez-dev://` URLs.
Both copies use the same speech model, vocabulary and history.
Keep the production bundle identifier and signing identity stable so upgrades retain access.
Open **EZ → Setup…** to check access or repeat the dictation trial.

| Change | Where to work |
| --- | --- |
| Speech, menus, and shortcuts | [Sources/SpeakEz](../Sources/SpeakEz) |
| Cleanup, vocabulary, and transcription rules | [Sources/SpeakEzKit](../Sources/SpeakEzKit) |
| Welcome window and practice field | [Onboarding](../Sources/SpeakEz/Onboarding) |
| Update options | [AppUpdates.swift](../Sources/SpeakEz/AppUpdates.swift) |
| Download page and demo | [docs/index.html](../docs/index.html) and [docs/site](../docs/site) |
| Disk image art and icon positions | [Scripts/installer](../Scripts/installer) |
| Wordmark and app icon | [Assets/speakEZ.svg](../Assets/speakEZ.svg) and [Scripts/make-icon.swift](../Scripts/make-icon.swift) |
| Website icons and link preview | [docs/site/ez-gold.svg](../docs/site/ez-gold.svg) and [Scripts/make-site-assets.swift](../Scripts/make-site-assets.swift) |

After changing the artwork, run `swift Scripts/make-icon.swift` and `swift Scripts/make-site-assets.swift` from the repository root.
Commit the generated files alongside their sources.

To try the website locally, run `python3 -m http.server 8080 --bind 127.0.0.1 --directory docs` and open [localhost](http://127.0.0.1:8080).
GitHub Pages publishes the contents of `docs/` on `main`.
The [download button](https://github.com/AxelVandenHeuvel/speak-ez/releases/latest/download/speakEZ.dmg) always points at the latest release.
Keep the filename `speakEZ.dmg` stable.

## Ship an update

Run these commands on the signing Mac with a clean checkout of `main`.
Use the next unused version in place of the example.

```sh
./Scripts/release.sh next 0.1.5
```

Write the user-facing changes in the new `Releases/0.1.5.md` file.
Those notes appear on GitHub and inside the app.
The [VERSION](../VERSION) file sets the app version, tag, and numeric build number.
Use three numbers with minor and patch below 100.

```sh
git add VERSION Releases/0.1.5.md
git commit -m "Prepare speakEZ 0.1.5"
./Scripts/release.sh build
```

The build runs the unit, updater, and real speech tests.
It signs the app and its nested components, notarizes and staples both the app and the disk image, then verifies the mounted app and signs the Sparkle feed.
Inspect `build/releases/0.1.5/speakEZ.dmg` before publishing.
The command refuses to overwrite a previously verified release directory.

```sh
git push origin main
./Scripts/release.sh publish
```

Publishing checks that the exact source commit is on GitHub.
It creates a tagged release with the DMG and SHA-256 checksum, downloads and verifies the published DMG, commits the signed update feed, and updates the [Homebrew cask](https://github.com/AxelVandenHeuvel/homebrew-tap/blob/main/Casks/speakez.rb).
The app uses a version-specific URL so an older feed still points to the file it signed.
The site and README need no edits for routine version bumps.

If publication stops after the GitHub release is created, fix the reported issue and run `./Scripts/release.sh publish` again from the same checkout.
The script checks the existing tag and downloaded file before resuming.
To keep Homebrew unchanged, use `publish --skip-tap`.
Never replace an asset that a signed feed already references.
Release a higher version for corrections.

## One-time setup on a release Mac

- Install the Swift toolchain, GitHub CLI, and [uv](https://docs.astral.sh/uv/).
  The installer uses an isolated Python environment with [pinned dependencies](../Scripts/installer/requirements.txt).
- Authenticate `gh` and Git with write access to the app repository and Homebrew tap.
- Install the Developer ID Application certificate with its private key in Keychain.
  If multiple identities are available, set `SPEAKEZ_SIGN_IDENTITY` to the full certificate name.
- Configure `xcrun notarytool store-credentials speakez-notary` interactively.
  Set `NOTARY_PROFILE` if you use a different profile name.
- Keep the original Sparkle private key in the login Keychain under the `speakEZ` account.
  Only the [public key](../Resources/SparklePublicKey.txt) belongs in Git.
  Preserve a secure backup of the signing key separately.
  When moving Macs, restore the same key using [Sparkle’s key management instructions](https://sparkle-project.org/documentation/).
  Generating a replacement key breaks verification for existing installations.

For a local installer preview without release credentials, run `./Scripts/release.sh preview`.
It writes `build/preview/speakEZ.dmg` without publishing or enabling self-updates.

## Updates

The first update-capable version is 0.1.4.
People on older builds need to install it or a newer DMG once.
Update checks and automatic installation are opt-in under **EZ → Updates**.
The updater verifies the feed and the download separately.
Do not hand-edit or autoformat `docs/appcast.xml` because that changes the signed bytes.
