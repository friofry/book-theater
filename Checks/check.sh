#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -f "$out/test"; rmdir "$out"' EXIT
swiftc -frontend -parse Reader/*.swift
plutil -lint -- PaperTheatre.xcodeproj/project.pbxproj Reader/Mac.entitlements
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.automation.apple-events' Reader/Mac.entitlements)" = true
swiftc -import-objc-header Reader/Bridge.h Reader/Pages.swift Reader/EPUB.swift Reader/Scenery.swift Reader/Kindle.swift Reader/Gmail.swift Reader/Collections.swift Reader/CloudShelf.swift Reader/ReadingHistory.swift Reader/Casting.swift Reader/Production.swift Reader/CodexLink.swift Reader/ArtSheets.swift Reader/Typesetter.swift Checks/Workshop.swift Checks/main.swift -lz -o "$out/test"
"$out/test" "$@"
if [ "$#" -gt 0 ]; then /usr/bin/python3 Checks/epub.py "$@"; fi
