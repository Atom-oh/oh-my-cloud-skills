# remarp for Mac

A native macOS editor and presenter for Remarp decks. The app uses AppKit, system WebKit and the same compiler as the presentation plugin. Its sharing service keeps immutable audience versions at a stable URL. All edits and presentation playback work locally after downloading a deck.

## Build on a Mac

Use macOS 13 or later, Xcode Command Line Tools with Swift 5.8 or later, and Python 3.9 or later. The first build fetches a checksum-pinned PyYAML source archive and caches it under `build/`. From the repository root:

```bash
./tools/remarp-mac/scripts/build.sh --run
```

The script builds for the current Mac's architecture, runs the clock check, applies an ad hoc signature and prints the executable and bundle sizes. Use **File → Open** (⌘O) or Finder’s **Open With → remarp** on a compiled Remarp HTML file. Opening HTML preserves the built slides and their local resources in a playback-only copy. Keep the HTML beside its assets. When its metadata identifies a nearby Remarp source, **Home → Edit Source** opens a separate editable copy. You can also open a Remarp project directly or try `tools/remarp-mac/tests/example.remarp.md`. The app lives at `tools/remarp-mac/build/remarp.app`. Outside distribution with Developer ID signing and notarization requires separate Apple credentials.

## Package the app and VS Code extension

Install Node.js 22 and npm. From the same checkout:

```bash
./tools/remarp-mac/scripts/package-release.sh
```

The script builds the Mac app and the existing `aws-cloud-skills.remarp-vscode` extension, then writes both assets under `tools/remarp-mac/build/release/`. The app ZIP names its CPU architecture and preserves the bundle layout. The VSIX names the extension version from its manifest. Use **Extensions: Install from VSIX…** in VS Code to install a downloaded extension. The online Visual Studio Marketplace has a separate publishing process.

To attach the two locally tested files to a new draft with the GitHub CLI, run the following from a clean checkout of a commit already on GitHub. Choose an unused release tag and the VSIX version printed by the packaging script.

```bash
gh release create remarp-v0.1.0 --draft --target "$(git rev-parse HEAD)" \
  --title 'remarp 0.1.0' --notes 'Mac app and VS Code extension' \
  "tools/remarp-mac/build/release/remarp-macos-$(uname -m).zip" \
  tools/remarp-mac/build/release/remarp-vscode-0.3.1.vsix
```

For a CI-built GitHub Release, push a new `remarp-v*` tag on the tested commit. The **Package Remarp tools** workflow creates a draft release with both files. Review the draft and publish it when ready. A manual workflow run builds both artifacts for testing. Release archives stay outside the plugin packages and Git history.

## Present and share

The native menus and four ribbon tabs use Korean labels. **홈** includes New, Open, recent documents, source editing, slide insertion, save and publish. **서식** controls body size, its scope and private note size. **슬라이드 쇼** controls presenter mode and starting position. **AI** selects and configures the agent and reviews suggestions. ⌘N creates a local deck, ⌘S saves, ⌘Return presents from the beginning, and ⇧⌘Return starts at the current slide. During a presentation use the Slide Show menu to pause the timer, switch screens or finish.

Import a Markdown file or a multi-block Remarp project to edit and publish. Select a slide to edit its source, notes and text size. Agent settings accept individual Claude, Codex and Kiro executable paths and models. Review a proposed body or notes change before applying it. In presenter mode an extended display shows the audience slides and the Mac displays notes, previews and elapsed time. Press P to toggle presenter view and Esc to end the session.

To try the sharing API on the same Mac:

```bash
cd tools/remarp-mac
read -rsp 'Create key: ' REACTIVE_CREATE_KEY && export REACTIVE_CREATE_KEY
python3 service/server.py --db decks.sqlite3 --port 8787
```

Publish to `http://127.0.0.1:8787/d/my-talk/`. Choose a random deck edit key on first publish and provide the service create key. Share the stable URL with the audience and the edit key separately with editors. For remote use, put an HTTPS reverse proxy in front of the service and forward `/d/`, `/api/` and `/v/`. Existing local drafts and settings use the original library location and bundle identifier.

Run `python3 -B -m unittest discover -s tests -v` from this directory. On a Mac with an extended display, verify screen swap, projector reconnection, pause/resume and offline playback with your own deck.
