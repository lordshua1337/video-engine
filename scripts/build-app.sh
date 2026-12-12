#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /absolute/output/directory\n' "$0" >&2
    exit 2
fi
out=$1
repo=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/video-engine-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
export CLANG_MODULE_CACHE_PATH="$stage/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$stage/modules"
mkdir -p "$stage/modules" "$out"
opts=()
if [[ ${VIDEO_ENGINE_NESTED_SANDBOX:-0} == 1 ]]; then opts+=(--disable-sandbox); fi
swift build ${opts[@]+"${opts[@]}"} --package-path "$repo" --scratch-path "$stage/build" --manifest-cache local --jobs 4 -c release
bin=$(swift build ${opts[@]+"${opts[@]}"} --package-path "$repo" --scratch-path "$stage/build" --manifest-cache local -c release --show-bin-path)
app="$out/Video Engine.app"
[[ ! -e "$app" && ! -e "$out/video-engine" ]] || { printf 'Output app or CLI already exists.\n' >&2; exit 2; }
mkdir -p "$app/Contents/MacOS"
cp "$bin/VideoStudio" "$app/Contents/MacOS/VideoStudio"
cp "$bin/video-engine" "$out/video-engine"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>VideoStudio</string>
<key>CFBundleIdentifier</key><string>ai.prometheus.video-engine</string>
<key>CFBundleName</key><string>Video Engine</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app" "$out/video-engine"
