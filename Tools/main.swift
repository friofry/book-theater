import Foundation
import ImageIO

func run() throws {
  guard CommandLine.arguments.count == 4 else { throw BookError.invalid }
  let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
  let (source, folder, output) = (urls[0], urls[1], urls[2])
  let novel = try Novel.load(source)
  let data = try Data(contentsOf: folder.appendingPathComponent("Scenes.json"))
  guard data.count <= 2 * 1024 * 1024 else { throw BookError.limit }
  let scenes = try JSONDecoder().decode([Illustration].self, from: data)
  try Theater.validate(scenes, chapters: novel.chapters.count)
  try JSONEncoder().encode(novel.chapters.map(\.source))
    .write(to: output.appendingPathComponent("chapters.json"))
  for scene in scenes {
    try autoreleasepool {
      let cards = try CardPrint.pieces(scene) { name in
        let file = folder.appendingPathComponent(name)
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count <= 16 * 1024 * 1024 else { throw BookError.limit }
        return bytes
      }
      let preview = try CardPrint.preview(cards, width: 1600, opaque: true)
      let file = output.appendingPathComponent("plate-\(scene.chapter).jpg")
      guard
        let dest = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)
      else { throw BookError.invalid }
      CGImageDestinationAddImage(
        dest, preview, [kCGImageDestinationLossyCompressionQuality: 0.89] as CFDictionary)
      guard CGImageDestinationFinalize(dest) else { throw BookError.invalid }
    }
  }
}

do { try run() } catch {
  fputs("Could not render the book: \(error)\n", stderr)
  exit(1)
}
