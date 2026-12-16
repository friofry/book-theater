#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -f "$out/test"; rmdir "$out"' EXIT
swiftc -frontend -parse Reader/*.swift
plutil -lint -- PaperTheatre.xcodeproj/project.pbxproj
swiftc -import-objc-header Reader/Bridge.h Reader/Pages.swift Reader/EPUB.swift Reader/Scenery.swift Checks/main.swift -lz -o "$out/test"
"$out/test" "$@"
if [ "$#" -gt 0 ]; then /usr/bin/python3 Checks/epub.py "$1"; fi
