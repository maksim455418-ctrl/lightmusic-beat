#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=.build/LightMusicBeat3.app
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
mkdir -p "$app/Contents/Resources"
cp Beat.icns "$app/Contents/Resources/"
swiftc -O -module-cache-path .build/cache main.swift -o "$app/Contents/MacOS/LightMusicBeat3"
codesign -s - --force "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/LightMusicBeat3" --test
