"""Add self-contained paper scenes and ordinary XHTML illustrations to EPUB 3."""
import json
import os
import posixpath
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote
from xml.dom import minidom
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

OPF = 'http://www.idpf.org/2007/opf'
XHTML = 'http://www.w3.org/1999/xhtml'
DIRECTORY = 'book-theater/v1/'


def illustrated_page(source, chapter, picture, caption):
    doc = minidom.parseString(source)
    body = doc.getElementsByTagNameNS(XHTML, 'body')[0]
    container = doc.createElementNS(XHTML, 'div')
    container.setAttribute('xmlns', XHTML)
    image = doc.createElementNS(XHTML, 'img')
    image.setAttribute('src', quote(posixpath.relpath(picture, posixpath.dirname(chapter))))
    image.setAttribute('alt', caption)
    image.setAttribute('style', 'display:block;width:100%;height:auto;margin:1em auto')
    container.appendChild(image)
    body.insertBefore(container, body.firstChild)
    return doc.toxml(encoding='utf-8')


def bake(book, art, temp, out):
    if 'META-INF/signatures.xml' in book.namelist() or 'META-INF/encryption.xml' in book.namelist():
        raise ValueError("Use an unsigned, unencrypted EPUB")
    if len(set(book.namelist())) != len(book.namelist()) or sum(i.file_size for i in book.infolist()) > 256_000_000:
        raise ValueError("Duplicate entries or oversized source")
    container = minidom.parseString(book.read('META-INF/container.xml'))
    package = container.getElementsByTagNameNS('*', 'rootfile')[0].getAttribute('full-path')
    folder = posixpath.dirname(package)
    prefix = posixpath.join(folder, DIRECTORY)
    doc = minidom.parseString(book.read(package))
    if not doc.documentElement.getAttribute('version').startswith('3'):
        raise ValueError("Use an EPUB 3 source")
    manifest = doc.getElementsByTagNameNS(OPF, 'manifest')[0]
    if any(name.startswith(prefix) for name in book.namelist()):
        raise ValueError("Bake from the original book, not a previously baked copy")
    for meta in doc.getElementsByTagNameNS(OPF, 'meta'):
        if meta.getAttribute('property') == 'dcterms:modified':
            stamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
            meta.replaceChild(doc.createTextNode(stamp), meta.firstChild)
    ids = {node.getAttribute('id') for node in doc.getElementsByTagName('*')}
    def item(name, media_type, fallback=None):
        identifier = 'bt-' + str(len(ids))
        while identifier in ids:
            identifier += '-1'
        ids.add(identifier)
        tag = (manifest.prefix + ':' if manifest.prefix else '') + 'item'
        node = doc.createElementNS(OPF, tag)
        for key, value in [('id', identifier), ('href', DIRECTORY + quote(name)), ('media-type', media_type)]:
            node.setAttribute(key, value)
        if fallback:
            node.setAttribute('fallback', fallback)
        manifest.appendChild(node)
        return identifier

    data = (art / 'Scenes.json').read_bytes()
    scenes = json.loads(data)
    sources = json.loads((temp / 'chapters.json').read_text())
    sheets, pages = set(), {}
    out.writestr('mimetype', b'application/epub+zip', compress_type=ZIP_STORED)
    for scene in scenes:
        n = scene['chapter']
        source = sources[n - 1]
        if source in pages:
            raise ValueError('Duplicate illustrated chapter in spine')
        name = f'plate-{n}.jpg'
        image_id = item(name, 'image/jpeg')
        out.write(temp / name, prefix + name, compress_type=ZIP_STORED)
        pages[source] = illustrated_page(book.read(source), source, prefix + name, scene['caption'])
        sheets.add(scene['file'])
        sheets.update(layer['sheet'] for layer in scene['layers'] if layer.get('sheet'))
    item('Scenes.json', 'application/json', image_id)
    out.writestr(prefix + 'Scenes.json', data)
    for name in sorted(sheets):
        if Path(name).name != name or not name.endswith('.png') or (art / name).is_symlink():
            raise ValueError('Expected a local PNG sheet')
        item(name, 'image/png')
        out.write(art / name, prefix + name, compress_type=ZIP_STORED)
    pages[package] = doc.toxml(encoding='utf-8')
    for name in book.namelist():
        if name != 'mimetype':
            out.writestr(name, pages[name] if name in pages else book.read(name))


def main(source, art, destination, temp):
    if destination.resolve() == source.resolve():
        raise ValueError("Choose a separate output file")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as work:
        path = Path(work) / 'book.epub'
        with ZipFile(source) as book, ZipFile(path, 'w', ZIP_DEFLATED) as out:
            bake(book, art, temp, out)
        if path.stat().st_size >= 256_000_000:
            raise ValueError("Output exceeds the reader size limit")
        os.replace(path, destination)
    print(destination)


if __name__ == '__main__':
    main(*map(Path, sys.argv[1:]))
