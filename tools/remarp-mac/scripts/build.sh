#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
    echo "macOS 13+ 및 Xcode Command Line Tools가 필요합니다." >&2
    exit 1
fi
dest="$PWD/build/remarp.app"
if [[ "${1:-}" == --update-test ]]; then
    dest="$PWD/build/update-test.app"
    : "${REMARP_PUBLIC_KEY:?Test builds require a temporary public key}"
fi
# REMARP_CHANNEL=personal points the app at the personal feed (scripts/release-personal.sh).
channel="${REMARP_CHANNEL:-stable}"
case "$channel" in
    stable) ;;
    personal) personal_feed=https://github.com/Atom-oh/oh-my-cloud-skills/releases/download/remarp-personal/appcast.xml ;;
    *) echo "REMARP_CHANNEL is stable or personal, not $channel." >&2; exit 1 ;;
esac
# Start from an empty bundle so files dropped from the app never linger in it.
rm -rf "$dest"
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources/app"
arch="$(uname -m)"
sparkle=build/Sparkle-2.11.0
flags=()
if [[ -n "${REMARP_PUBLIC_KEY:-}" ]]; then
    [[ "$arch" == arm64 && "$REMARP_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || {
        echo "Sparkle requires arm64 and a base64-encoded 32-byte REMARP_PUBLIC_KEY." >&2
        exit 1
    }
    bash scripts/sparkle.sh
    mkdir -p "$dest/Contents/Frameworks"
    ditto "$sparkle/Sparkle.framework" "$dest/Contents/Frameworks/Sparkle.framework"
    cp "$sparkle/LICENSE" "$dest/Contents/Resources/Sparkle-LICENSE"
    flags=(-F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
    if [[ "${1:-}" == --update-test ]]; then flags+=(-D UPDATE_TEST tests/swift/UpdateMenuCheck.swift); fi
fi
# The Rust core is a static library linked into the app; the app calls it through core/include.
MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release --quiet --manifest-path core/Cargo.toml
core_lib="core/target/release/libremarp_core.a"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" app/Sources/Presenter/SessionClock.swift tests/swift/ClockCheck.swift -o build/clock-check
build/clock-check
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" app/Sources/App/UpdateChannel.swift tests/swift/UpdateChannelCheck.swift -o build/update-channel-check
build/update-channel-check
sources=()
while IFS= read -r file; do sources+=("$file"); done < <(find app/Sources -name '*.swift' | sort)
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization -target "${arch}-apple-macosx13.0" \
    -framework AppKit -framework WebKit -framework CoreGraphics \
    -framework AuthenticationServices -framework Security \
    -import-objc-header core/include/remarp_core.h "$core_lib" \
    ${flags[@]+"${flags[@]}"} "${sources[@]}" -o "$dest/Contents/MacOS/remarp"
strip -x "$dest/Contents/MacOS/remarp"
# Window layout check: AppKit only, no network. Built from the app sources minus their entry point.
checked=()
for file in "${sources[@]}"; do [[ "$file" == app/Sources/App/main.swift ]] || checked+=("$file"); done
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" -framework AppKit -framework WebKit -framework AuthenticationServices -framework Security \
    -import-objc-header core/include/remarp_core.h "$core_lib" \
    "${checked[@]}" tests/swift/LayoutCheck/main.swift -o build/layout-check
build/layout-check
cp app/Info.plist "$dest/Contents/"
# The displayed name. Update-test builds rename the bundle and keep their own name.
if [[ "${1:-}" != --update-test ]]; then
    cp -R app/Resources/en.lproj app/Resources/ko.lproj "$dest/Contents/Resources/"
fi
if [[ -n "${REMARP_PUBLIC_KEY:-}" ]]; then
    plutil -insert SUPublicEDKey -string "$REMARP_PUBLIC_KEY" "$dest/Contents/Info.plist"
fi
if [[ "$channel" == personal ]]; then
    plutil -replace SUFeedURL -string "$personal_feed" "$dest/Contents/Info.plist"
fi
# Rebuild the icon when either source image or the iconset generator changes.
icon="$PWD/build/AppIcon.icns"
if [[ ! -f "$icon" || scripts/make-icon.swift -nt "$icon" ||
      app/Resources/AppIcon.png -nt "$icon" || app/Resources/AppIcon-small.png -nt "$icon" ]]; then
    iconset="$(mktemp -d)/AppIcon.iconset"
    swift scripts/make-icon.swift "$iconset"
    iconutil -c icns "$iconset" -o "$icon"
fi
cp "$icon" "$dest/Contents/Resources/AppIcon.icns"
# document_html.py renders PPTX and PDF imports into v1 pages, with pptx_shapes.py, pptx_chart.py,
# metafile.py (EMF, WMF) and svg_clean.py for the drawings; assist_api.py is the optional AI SDK
# bridge (its SDK is installed in the user's Python, never bundled or needed to import a document).
# publish_check.py scores the audience folder before the publish confirmation.
cp app/rebuild.py app/compile.py app/document_html.py app/pptx_shapes.py app/pptx_chart.py \
   app/metafile.py app/svg_clean.py app/assist_api.py app/techniques.py app/publish_check.py \
   app/presenter.js app/compat.js \
   "$dest/Contents/Resources/app/"
vendor="$dest/Contents/Resources/vendor"
compiler="../../plugins/aws-content-plugin/skills/reactive-presentation"
mkdir -p "$vendor/yaml"
# Bundle pure Python modules only, keeping native wheels and library source out of Git.
archive="$PWD/build/pyyaml-6.0.3.tar.gz"
digest=d76623373421df22fb4cf8817020cbb7ef15c725b9d5e45f17e189bfc384190f
if ! printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c --status 2>/dev/null; then
    curl -fLsS --retry 3 -o "$archive" https://files.pythonhosted.org/packages/05/8e/961c0007c59b8dd7729d542c61a4d537767a59645b82a0b521206e1e25c2/pyyaml-6.0.3.tar.gz
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c
tar -xzf "$archive" -C "$vendor" --strip-components 2 pyyaml-6.0.3/lib/yaml
tar -xOf "$archive" pyyaml-6.0.3/LICENSE > "$vendor/yaml/LICENSE"
mkdir -p "$vendor/remarp/scripts" "$vendor/remarp/assets"
cp "$compiler"/scripts/{remarp_to_slides,remarp_studio,archify_icons,rp_html}.py "$vendor/remarp/scripts/"
cp "$compiler"/assets/*.js "$compiler"/assets/*.css "$vendor/remarp/assets/"
# Named themes shipped with the skill; the compiler looks for them in ../themes.
cp -R "$compiler/themes" "$vendor/remarp/themes"
# The compiler finds these by paths relative to its own file: scene modules three levels up
# (../../line-art-scene/assets) and the icon library beside its skill folder (icons/).
mkdir -p "$vendor/line-art-scene/assets"
cp ../../plugins/aws-content-plugin/skills/line-art-scene/assets/*.js \
   ../../plugins/aws-content-plugin/skills/line-art-scene/assets/*.css "$vendor/line-art-scene/assets/"
cp -R "$compiler/icons" "$vendor/remarp/icons"
# archify_icons.py reads the shared AWS icon vocabulary from its sibling skill by relative path.
mkdir -p "$vendor/architecture-diagram/scripts"
cp ../../plugins/aws-content-plugin/skills/architecture-diagram/scripts/layout_aws.py "$vendor/architecture-diagram/scripts/"
cp ../../LICENSE "$vendor/remarp/LICENSE"
# The animation request's technique contracts: plugin reference files, copied by the catalog itself.
python3 -B app/techniques.py bundle "$vendor" > /dev/null
# Bundle check: the bundled compile.py, not the checkout's, builds a deck that uses a line-art
# scene and AWS icons, and both reach the deck's common/ folder.
smoke="$(mktemp -d)"
cp ../../plugins/aws-content-plugin/skills/line-art-scene/templates/scene-example.remarp.md "$smoke/deck.md"
python3 -B "$dest/Contents/Resources/app/compile.py" build "$smoke" "$smoke/out" deck.md > "$smoke/reply.json"
for need in common/line-art-scene/ink.js common/line-art-scene/flowscene.js \
            common/aws-icons/services/Arch_AWS-Lambda_48.svg common/aws-icons/groups/AWS-Cloud_32.svg; do
    [[ -f "$smoke/out/$need" ]] || { echo "bundle check: $need missing from a bundled build" >&2; exit 1; }
done
# A bundled theme applies by name from the bundle, without anything in the home folder.
mkdir -p "$smoke/themed"
printf '%s\n' --- 'remarp: true' 'theme:' '  name: aws-2026' --- '' '## Theme smoke' > "$smoke/themed/deck.md"
env HOME="$smoke" REMARP_THEME_PATH= python3 -B "$dest/Contents/Resources/app/compile.py" build "$smoke/themed" "$smoke/themed-out" deck.md > /dev/null
[[ -f "$smoke/themed-out/common/pptx-theme/theme-override.css" ]] ||
    { echo "bundle check: the bundled theme is missing from a bundled build" >&2; exit 1; }
python3 -B -c 'import sys; sys.path[:0] = sys.argv[1:]; import archify_icons; assert archify_icons._load_arch_stems()' \
    "$vendor/remarp/scripts" "$vendor" || { echo "bundle check: archify icon stems do not load" >&2; exit 1; }
python3 -B "$dest/Contents/Resources/app/techniques.py" check > /dev/null ||
    { echo "bundle check: technique contracts do not resolve" >&2; exit 1; }
# A PDF page through the bundled document renderer: a v1 page linking the offline framework, its
# image as an asset, and the page's text kept out of the page.
printf '%s' '{"title":"smoke.pdf","pages":[{"lines":["Bundle smoke text"],"width":960,"height":540,"images":["iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0RUAAAAASUVORK5CYII="]}]}' |
    python3 -B "$dest/Contents/Resources/app/compile.py" document > "$smoke/document.json"
python3 -B -c 'import json, sys
reply = json.load(open(sys.argv[1]))
assert "_fw/4.0/remarp.js" in reply["html"] and "Bundle smoke text" not in reply["html"], "document page"
assert len(reply["assets"]) == 1 and [t["text"] for t in reply["document_text"].values()] == ["Bundle smoke text"], "document assets"' \
    "$smoke/document.json" || { echo "bundle check: the document renderer does not run from the bundle" >&2; exit 1; }
# The pre-publish check scores the bundled build's output from the bundle.
mkdir -p "$smoke/public"
cp -R "$smoke/out/common" "$smoke/public/common"
cp "$smoke/out/$(python3 -B -c 'import json, sys; print(json.load(open(sys.argv[1]))["html"])' "$smoke/reply.json")" "$smoke/public/index.html"
python3 -B -c 'import json, sys; print(json.dumps({"folder": sys.argv[1], "slides": None}))' "$smoke/public" |
    python3 -B "$dest/Contents/Resources/app/compile.py" publish-check > "$smoke/check.json" ||
    { echo "bundle check: the publish check does not run from the bundle" >&2; exit 1; }
python3 -B -c 'import json, sys
reply = json.load(open(sys.argv[1]))
assert reply["max"] == 100 and reply["slides"] > 0 and 0 <= reply["score"] <= 100, "publish check"' \
    "$smoke/check.json" || { echo "bundle check: the publish check does not run from the bundle" >&2; exit 1; }
echo "bundle check: scene modules, AWS icons, archify icon stems, technique contracts, the document renderer and the publish check resolve from the bundle"
rm -rf "$smoke"
codesign --force --sign - "$dest"
codesign --verify --strict "$dest"
# The bundle keeps the file name remarp.app; macOS must still show it as Slidory.
if [[ "${1:-}" != --update-test ]]; then
    xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx13.0" tests/swift/NameCheck.swift -o build/name-check
    build/name-check "$dest"
fi
echo "Mac executable (bytes)"
wc -c < "$dest/Contents/MacOS/remarp"
echo "Application bundle (KiB on disk)"
du -sk "$dest"
if [[ "${1:-}" == --run ]]; then open "$dest"; fi
