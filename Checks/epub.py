"""Check chapter images and ZIP resources independently of the reader."""
import hashlib
import json
import sys
from pathlib import Path
from urllib.parse import unquote
from xml.etree import ElementTree as ET
from zipfile import ZIP_STORED, ZipFile


def check(path, static=False):
    with ZipFile(path) as z:
        first = z.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == ZIP_STORED
        assert z.read(first) == b"application/epub+zip"
        assert z.testzip() is None
        assert len(z.namelist()) == len(set(z.namelist()))
        package = ET.fromstring(z.read("book.opf"))
        items = {i.attrib["id"]: i.attrib for i in package.findall(".//{*}item")}
        files = {unquote(i["href"]): i for i in items.values()}
        assert set(files).issubset(z.namelist())
        prefix = "book-theater/v1/"
        resources = {n for n in z.namelist() if n.startswith(prefix)}
        assert resources <= set(files)
        original = json.loads(Path("Book/Scenes.json").read_bytes())
        manifest = prefix + "Scenes.json"
        if static:
            assert resources == {prefix + f"plate-{s['chapter']}.jpg" for s in original}
        else:
            scenes = json.loads(z.read(manifest))
            for scene in scenes:
                for obj, key in [(scene, "file")] + [(layer, "sheet") for layer in scene["layers"] if layer.get("sheet")]:
                    asset = files[prefix + obj[key]]
                    if obj[key].endswith(".heic"):
                        assert asset["media-type"] == "image/heic"
                        assert items[asset["fallback"]]["media-type"] == "image/jpeg"
                        obj[key] = obj[key][:-5] + ".png"
                    else:
                        assert asset["media-type"] == "image/png"
            assert scenes == original
        prints = set()
        for scene in original:
            n = scene["chapter"]
            chapter = ET.fromstring(z.read(f"c{n}.xhtml"))
            image, = chapter.findall(".//{*}img")
            assert image.attrib["alt"] == scene["caption"]
            assert image.attrib["src"] == prefix + f"plate-{n}.jpg"
            jpeg = z.read(image.attrib["src"])
            assert jpeg.startswith(b"\xff\xd8")
            digest = hashlib.sha256(jpeg).digest()
            assert digest not in prints, f"Duplicate illustration in chapter {n}"
            prints.add(digest)
        print(f"{path}: manifest, CRC, {len(original)} XHTML images and alternative text verified.")


if __name__ == "__main__":
    check(sys.argv[1])
    for path in sys.argv[2:]:
        check(path, static=True)
    if len(sys.argv) > 3:
        assert Path(sys.argv[3]).stat().st_size < 14_000_000
