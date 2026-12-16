"""Check the packaged edition from a reader that only sees standard XHTML."""
import json
import sys
from pathlib import Path
from xml.etree import ElementTree as ET
from zipfile import ZIP_STORED, ZipFile


def check(path):
    with ZipFile(path) as z:
        first = z.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == ZIP_STORED
        assert z.read(first) == b"application/epub+zip"
        assert z.testzip() is None
        assert len(z.namelist()) == len(set(z.namelist()))
        package = ET.fromstring(z.read("book.opf"))
        items = {i.attrib["id"]: i.attrib["href"] for i in package.findall(".//{*}item")}
        assert set(items.values()).issubset(z.namelist())
        prefix = "book-theater/v1/"
        manifest = prefix + "Scenes.json"
        assert z.read(manifest) == Path("Book/Scenes.json").read_bytes()
        assert {n for n in z.namelist() if n.startswith(prefix)} <= set(items.values())
        for scene in json.loads(z.read(manifest)):
            n = scene["chapter"]
            chapter = ET.fromstring(z.read(f"c{n}.xhtml"))
            image, = chapter.findall(".//{*}img")
            assert image.attrib["alt"] == scene["caption"]
            assert image.attrib["src"] == prefix + f"plate-{n}.jpg"
            assert z.read(image.attrib["src"]).startswith(b"\xff\xd8")
        print("EPUB manifest, CRC, XHTML images and alternative text verified.")


if __name__ == "__main__":
    check(sys.argv[1])
