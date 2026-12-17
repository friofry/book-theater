import Foundation
import ImageIO

// Preserve the atlas pixel grid: every path and hinge still uses the original coordinates.
func compactSheet(_ bytes: Data, to url: URL) throws {
  guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { throw BookError.invalid }
  let compressed = NSMutableData()
  guard let dest = CGImageDestinationCreateWithData(compressed, "public.heic" as CFString, 1, nil)
  else { return }
  CGImageDestinationAddImage(
    dest, image, [kCGImageDestinationLossyCompressionQuality: 0.68] as CFDictionary)
  guard CGImageDestinationFinalize(dest), compressed.length < bytes.count,
    let encoded = CGImageSourceCreateWithData(compressed, nil),
    let decoded = CGImageSourceCreateImageAtIndex(encoded, 0, nil),
    decoded.width == image.width, decoded.height == image.height,
    decoded.alphaInfo == image.alphaInfo
  else { return }
  try (compressed as Data).write(to: url)
}

func run() throws {
  guard CommandLine.arguments.count == 5 else { throw BookError.invalid }
  let urls = CommandLine.arguments[1...3].map { URL(fileURLWithPath: $0) }
  let (source, folder, output) = (urls[0], urls[1], urls[2])
  let mode = CommandLine.arguments[4]
  let novel = try Novel.load(source)
  let data = try Data(contentsOf: folder.appendingPathComponent("Scenes.json"))
  guard data.count <= 2 * 1024 * 1024 else { throw BookError.limit }
  let scenes = try JSONDecoder().decode([Illustration].self, from: data)
  try Theater.validate(scenes, chapters: novel.chapters.count)
  try JSONEncoder().encode(novel.chapters.map(\.source))
    .write(to: output.appendingPathComponent("chapters.json"))
  try JSONEncoder().encode(NumberedEPUB.changes(from: source, book: novel))
    .write(to: output.appendingPathComponent("numbering.json"))
  // White-keyed paper needs exact RGB values, including where it is shared between scenes.
  var keep = Set(
    scenes.flatMap { scene in
      scene.layers.filter { $0.drawing == nil }.map { $0.sheet ?? scene.file }
    })
  for scene in scenes {
    try autoreleasepool {
      var originals: [String: Data] = [:]
      let cards = try CardPrint.pieces(scene, in: novel) { name in
        let file = folder.appendingPathComponent(name)
        guard name.hasSuffix(".png"),
          try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw BookError.invalid }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count <= 16 * 1024 * 1024 else { throw BookError.limit }
        if mode == "compact", keep.insert(name).inserted { originals[name] = bytes }
        return bytes
      }
      for (name, bytes) in originals {
        try compactSheet(
          bytes,
          to: output.appendingPathComponent(name).deletingPathExtension().appendingPathExtension(
            "heic"))
      }
      // Keep a full illustrated email attachment small even after MIME encoding.
      let width: CGFloat = mode == "original" ? 1600 : (mode == "kindle" ? 640 : 960)
      let preview = try CardPrint.preview(
        cards, width: width, opaque: true, trim: mode != "original")
      let file = output.appendingPathComponent("plate-\(scene.chapter).jpg")
      guard
        let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)
      else { throw BookError.invalid }
      let quality = mode == "original" ? 0.89 : (mode == "kindle" ? 0.54 : 0.77)
      CGImageDestinationAddImage(
        dest, preview, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
      guard CGImageDestinationFinalize(dest) else { throw BookError.invalid }
    }
  }
}

do { try run() } catch {
  fputs("Could not render the book: \(error)\n", stderr)
  exit(1)
}
