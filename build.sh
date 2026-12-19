#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=.build/LightMusicBeat3.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources"
cp Beat.icns "$app/Contents/Resources/"
swiftc -O -module-cache-path .build/cache main.swift -o "$app/Contents/MacOS/LightMusicBeat3"
if [[ "${1:-}" == "--adhoc" ]]; then
 codesign -s - --force "$app"
else
identity=$(security find-identity -p codesigning | awk '/"LightMusic Local Signing"/ {print $2}')
if [[ ! "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
 echo "Expected exactly one LightMusic Local Signing identity in Keychain" >&2
 exit 1
fi
pin="$HOME/Library/Application Support/LightMusicBeat3/signing.sha1"
if [[ ! -f "$pin" || "$(cat "$pin")" != "$identity" ]]; then
 echo "Missing or changed signing certificate. Check $pin" >&2
 exit 1
fi
codesign -s "$identity" --force "$app"
codesign --verify -R="identifier \"local.maksim.LightMusicBeat3\" and certificate leaf = H\"$identity\"" "$app"
fi
codesign --verify --strict "$app"
"$app/Contents/MacOS/LightMusicBeat3" --test
