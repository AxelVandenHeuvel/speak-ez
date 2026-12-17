"""Local release tools. Run ./Scripts/release.sh --help from the source checkout."""

import argparse
import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "AxelVandenHeuvel/speak-ez"
SITE = "https://speakez.live/"
GITHUB = f"https://github.com/{REPO}"
TOOLS = Path(".build/artifacts/sparkle/Sparkle/bin")
ACCOUNT = "speakEZ"
PROFILE = os.getenv("NOTARY_PROFILE") or "speakez-notary"
PUBLIC_KEY = Path("Resources/SparklePublicKey.txt")
VERSION = Path("VERSION")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def run(*args, env=None, capture=False):
    result = subprocess.run(args, check=True, text=True, env=env,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def output(*args):
    return run(*args, capture=True)


def parse_version(value):
    require(re.fullmatch(r"(0|[1-9][0-9]{0,3})(\.(0|[1-9][0-9]?)){2}", value),
            "Use major.minor.patch with minor and patch below 100.")
    return tuple(map(int, value.split(".")))


def next_version(current, new):
    require(parse_version(new) > parse_version(current), "Choose a higher release version.")
    notes = Path(f"Releases/{new}.md")
    require(not notes.exists(), f"{notes} already exists.")
    notes.write_text("-\n")
    VERSION.write_text(new + "\n")
    print(f"Write your release notes in {notes}, then commit VERSION and the notes.")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def shipping_identity():
    available = output("security", "find-identity", "-v", "-p", "codesigning")
    identities = re.findall(r'"(Developer ID Application: [^"]+)"', available)
    configured = os.getenv("SPEAKEZ_SIGN_IDENTITY")
    if configured:
        require(configured in identities, "SPEAKEZ_SIGN_IDENTITY is unavailable.")
        return configured
    require(len(identities) == 1, "Set SPEAKEZ_SIGN_IDENTITY to a Developer ID Application identity.")
    return identities[0]


def verify_key():
    actual = output(TOOLS / "generate_keys", "--account", ACCOUNT, "-p")
    require(actual == PUBLIC_KEY.read_text().strip(),
            "Sparkle key mismatch. Restore the original speakEZ signing key in Keychain.")
    return actual


def notarize(archive, target, receipt):
    response = output("xcrun", "notarytool", "submit", archive, "--keychain-profile",
                      PROFILE, "--wait", "--output-format", "json")
    receipt.write_text(response + "\n")
    result = json.loads(response)
    require(result["status"] == "Accepted",
            f"Notarization failed. Check xcrun notarytool log {result['id']} --keychain-profile {PROFILE}")
    run("xcrun", "stapler", "staple", target)
    run("xcrun", "stapler", "validate", target)


def make_image(app, image, work):
    run("swift", "Scripts/installer/background.swift", work)
    run("uv", "run", "--isolated", "--python", "3.13", "--with-requirements",
        "Scripts/installer/requirements.txt", "dmgbuild", "-s", "Scripts/installer/layout.py",
        "-D", f"app={app.resolve()}", "-D", f"background={work.resolve()}/background.png",
        "speakEZ", image)


def verify_image(image, version, shipping):
    run("hdiutil", "verify", image)
    if shipping:
        run("codesign", "--verify", "--strict", image)
        run("xcrun", "stapler", "validate", image)
        run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", image)
    with tempfile.TemporaryDirectory() as directory:
        mount = Path(directory)
        if int(platform.mac_ver()[0].split(".")[0]) >= 27:
            run("diskutil", "image", "attach", "--readOnly", "--nobrowse", "--mountPoint", mount, image)
        else:
            run("hdiutil", "attach", "-readonly", "-noautoopen", "-nobrowse", "-mountpoint", mount, image)
        try:
            name = "speakEZ" if shipping else "speakEZ Dev"
            app = mount / f"{name}.app"
            require(os.readlink(mount / "Applications") == "/Applications", "Missing Applications link.")
            run("codesign", "--verify", "--strict", "--deep", app)
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            require(info["CFBundleShortVersionString"] == version, "Installer version mismatch.")
            identifier = "dev.speakez.SpeakEz" if shipping else "dev.speakez.SpeakEz.dev"
            scheme = "speakez" if shipping else "speakez-dev"
            require(info["CFBundleIdentifier"] == identifier and info["CFBundleDisplayName"] == name
                    and info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == [scheme],
                    "Unexpected app identity or command scheme.")
            if shipping:
                run("xcrun", "stapler", "validate", app)
                run("spctl", "--assess", "--type", "execute", app)
                require(info.get("SUPublicEDKey") == PUBLIC_KEY.read_text().strip()
                        and info.get("SUFeedURL") == SITE + "appcast.xml"
                        and info.get("SURequireSignedFeed") and info.get("SURequireFeedBundleIdentifier"),
                        "Bundled update configuration does not match the signed feed.")
            else:
                require("SUFeedURL" not in info, "A local preview must not update itself.")
            return info["CFBundleVersion"]
        finally:
            run("diskutil", "eject", mount)


def verify_feed(directory, version, build):
    feed = directory / "appcast.xml"
    image = directory / "speakEZ.dmg"
    signer = TOOLS / "sign_update"
    run(signer, "--account", ACCOUNT, "--verify", feed)
    channel = ET.parse(feed).find("channel")
    item = channel.find("item")
    enclosure = item.find("enclosure")
    require(channel.findtext(SPARKLE + "bundleIdentifier") == "dev.speakez.SpeakEz"
            and item.findtext(SPARKLE + "shortVersionString") == version
            and item.findtext(SPARKLE + "version") == build, "Wrong app or version in update feed.")
    require(enclosure.get("url") == f"{GITHUB}/releases/download/v{version}/speakEZ.dmg"
            and int(enclosure.get("length")) == image.stat().st_size, "Bad download URL or file size.")
    run(signer, "--account", ACCOUNT, "--verify", image, enclosure.attrib[SPARKLE + "edSignature"])


def create_feed(directory, version, notes, build):
    # Use the tagged URL so the signature stays tied to these exact bytes.
    (directory / "speakEZ.md").write_text(notes)
    run(TOOLS / "generate_appcast", "--account", ACCOUNT, "--embed-release-notes",
        "--maximum-deltas", "0", "--download-url-prefix", f"{GITHUB}/releases/download/v{version}/",
        "--link", SITE, directory)
    verify_feed(directory, version, build)


def build_release(version, shipping):
    require(shutil.which("uv"), "Install uv with brew install uv to build disk images.")
    destination = Path("build/releases") / version if shipping else Path("build/preview")
    environment = os.environ.copy()
    for key in ("SPEAKEZ_SIGN_IDENTITY", "SPARKLE_PUBLIC_KEY", "SPARKLE_FEED_URL"):
        environment.pop(key, None)
    if shipping:
        require(not output("git", "status", "--porcelain"), "Commit or set aside changes first.")
        commit = output("git", "rev-parse", "HEAD")
        notes = Path(f"Releases/{version}.md").read_text().strip()
        require(notes and notes != "-", "Write release notes first.")
        require(not destination.exists(), f"Already built. Inspect {destination} before rebuilding.")
        identity = shipping_identity()
        run("swift", "package", "resolve")
        environment.update(SPEAKEZ_SIGN_IDENTITY=identity, SPARKLE_PUBLIC_KEY=verify_key())
        output("xcrun", "notarytool", "history", "--keychain-profile", PROFILE, "--output-format", "json")
        run("./Scripts/test.sh")
        run("./Scripts/test-updates.sh")
        run("./Scripts/integration.sh")

    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent.resolve()) as tmp:
        work = Path(tmp)
        staging = work / "artifacts"
        staging.mkdir()
        app = work / ("speakEZ.app" if shipping else "speakEZ Dev.app")
        image = staging / "speakEZ.dmg"
        run("./Scripts/bundle.sh", "release", app, env=environment)
        if shipping:
            archive = work / "notarize.zip"
            run("ditto", "-c", "-k", "--keepParent", app, archive)
            notarize(archive, app, staging / "app-notarization.json")
        make_image(app, image, work)
        if shipping:
            run("codesign", "--sign", identity, "--timestamp", image)
            notarize(image, image, staging / "dmg-notarization.json")
        build = verify_image(image, version, shipping)
        if shipping:
            create_feed(staging, version, notes, build)
            require(not output("git", "status", "--porcelain")
                    and output("git", "rev-parse", "HEAD") == commit,
                    "Source changed while building. Retry with a clean checkout.")
            (staging / "commit").write_text(commit + "\n")
            (staging / "SHA256SUMS").write_text(f"{digest(image)}  {image.name}\n")
            staging.rename(destination)
        else:
            destination.mkdir(exist_ok=True)
            image.replace(destination / image.name)
    print(f"Verified {destination}/speakEZ.dmg")


def update_tap(version, checksum):
    # Edit only these two fields so changes made in the tap survive a new release.
    with tempfile.TemporaryDirectory() as tmp:
        tap = Path(tmp)
        run("git", "clone", "--quiet", "--depth=1",
            "https://github.com/AxelVandenHeuvel/homebrew-tap.git", tap)
        cask = tap / "Casks/speakez.rb"
        original = cask.read_text()
        require("/v#{version}/speakEZ.dmg" in original, "Check the Homebrew download URL first.")
        match = re.search(r'^  version "([^"]+)"$', original, re.M)
        require(match and parse_version(match[1]) <= parse_version(version),
                "The Homebrew cask is newer or uses an unfamiliar format.")
        content = original
        for field, value in [("version", version), ("sha256", checksum)]:
            content, n = re.subn(fr'^  {field} "[^"]+"$', f'  {field} "{value}"', content, flags=re.M)
            require(n == 1, f"Check the cask's {field} field.")
        if content == original:
            return
        cask.write_text(content)
        run("ruby", "-c", cask)
        run("git", "-C", tap, "commit", "-m", f"Update speakEZ to {version}", "--", cask)
        run("git", "-C", tap, "push", "origin", "HEAD:main")


def publish(version, skip_tap):
    directory = Path("build/releases") / version
    image = directory / "speakEZ.dmg"
    feed = directory / "appcast.xml"
    require((directory / "commit").is_file(), "Run ./Scripts/release.sh build first.")
    commit = (directory / "commit").read_text().strip()
    public_feed = Path("docs/appcast.xml")
    require(output("git", "branch", "--show-current") == "main"
            and not output("git", "status", "--porcelain"), "Publish from a clean main checkout.")
    run("git", "fetch", "origin", "main")
    run("git", "merge-base", "--is-ancestor", commit, "origin/main")
    run("git", "merge-base", "--is-ancestor", "origin/main", "HEAD")
    require(not output("git", "diff", "--name-only", commit, "HEAD", "--", ".", ":!docs/appcast.xml"),
            "HEAD differs from the release build. Publish the exact commit you built.")
    verify_key()
    build = verify_image(image, version, True)
    verify_feed(directory, version, build)
    checksum = digest(image)
    sums = directory / "SHA256SUMS"
    require(sums.read_text().strip() == f"{checksum}  {image.name}", "Checksum mismatch.")
    tag = "v" + version
    latest = output("gh", "release", "view", "-R", REPO, "--json", "tagName", "--jq", ".tagName")
    if latest != tag:
        require(latest.startswith("v") and parse_version(latest[1:]) < parse_version(version),
                "This version would replace a newer release.")
        notes = Path(f"Releases/{version}.md").read_text().strip()
        page = directory / "github.md"
        page.write_text(
            f"**[Download speakEZ for Mac]({GITHUB}/releases/download/{tag}/speakEZ.dmg)**\n\n"
            "Requires Apple silicon and macOS 14 or later.\n"
            "Open the disk image, drag speakEZ to Applications, and launch it there.\n"
            f"[See the setup guide]({SITE}#setup).\n\n## What’s new\n\n{notes}\n")
        run("gh", "release", "create", tag, image, sums, "-R", REPO, "--target", commit, "--latest",
            "--title", f"speakEZ {version}", "--notes-file", page)
    asset_url = f"{GITHUB}/releases/download/{tag}/speakEZ.dmg"
    require(output("gh", "api", f"repos/{REPO}/commits/{tag}", "--jq", ".sha") == commit,
            "Release tag does not match the signed source.")
    with tempfile.TemporaryDirectory() as tmp:
        downloaded = Path(tmp) / "speakEZ.dmg"
        run("curl", "-fsSL", "--retry", "4", "--retry-all-errors", "--proto", "=https",
            "--max-time", "120", "-o", downloaded, asset_url)
        require(digest(downloaded) == checksum, "GitHub asset mismatch. Stopping before feed publication.")
    if not public_feed.exists() or public_feed.read_bytes() != feed.read_bytes():
        shutil.copyfile(feed, public_feed)
        run("git", "add", "--", public_feed)
        run("git", "commit", "-m", f"Publish the signed speakEZ {version} update feed", "--", public_feed)
    run("git", "push", "origin", "HEAD:main")
    if not skip_tap:
        update_tap(version, checksum)
    print(f"Published {asset_url}")


def main():
    os.chdir(ROOT)
    parser = argparse.ArgumentParser(prog="./Scripts/release.sh", description=__doc__)
    commands = parser.add_subparsers(dest="command")
    commands.add_parser("preview", help="Build a local DMG without Apple or Sparkle release keys (default)")
    bump = commands.add_parser("next", help="Set the next version and create release notes")
    bump.add_argument("version")
    commands.add_parser("build", help="Test, sign, notarize and verify without publishing")
    ship = commands.add_parser("publish", help="Publish verified artifacts, signed feed and Homebrew cask")
    ship.add_argument("--skip-tap", action="store_true", help="Leave the Homebrew cask unchanged")
    args = parser.parse_args()
    version = VERSION.read_text().strip()
    parse_version(version)
    if args.command == "next":
        next_version(version, args.version)
    elif args.command == "publish":
        publish(version, args.skip_tap)
    else:
        build_release(version, args.command == "build")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        if error.stdout:
            print(error.stdout, file=sys.stderr)
        sys.exit(f"{error.cmd[0]} failed (exit {error.returncode}).")
