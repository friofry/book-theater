#!/bin/sh
set -eu
cd "$SRCROOT"
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Book"
mkdir -p "$dest"
for file in Portraits.json cast.png family.png; do
  cp "Book/$file" "$dest/$file"
done
if [ ! -f "$dest/anna-kindle.epub" ] || [ ! -f "$dest/anna.epub" ] || [ ! -f "$dest/anna-books.epub" ] || [ -n "$(find Book Tools Reader/Pages.swift Reader/EPUB.swift Reader/Scenery.swift Reader/Bridge.h -type f -newer "$dest/anna.epub" -print -quit)" ]; then
  Tools/bake --kindle Book/anna.epub Book "$dest/anna-kindle.epub"
  Tools/bake --static Book/anna.epub Book "$dest/anna-books.epub"
  Tools/bake Book/anna.epub Book "$dest/anna.epub"
fi
