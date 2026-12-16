#!/bin/sh
set -eu
cd "$SRCROOT"
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Book"
mkdir -p "$dest"
for file in Portraits.json cast.png family.png; do
  cp "Book/$file" "$dest/$file"
done
if [ ! -f "$dest/anna.epub" ] || [ -n "$(find Book Tools Reader/Pages.swift Reader/EPUB.swift Reader/Scenery.swift Reader/Bridge.h -type f -newer "$dest/anna.epub" -print -quit)" ]; then
  Tools/bake Book/anna.epub Book "$dest/anna.epub"
fi
