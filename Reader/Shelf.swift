import PDFKit
import SwiftUI

struct LocalPDF: UIViewRepresentable {
  let file: URL
  func makeUIView(context: Context) -> PDFView {
    let pdf = PDFView()
    pdf.document = PDFDocument(url: file)
    pdf.autoScales = true
    pdf.displayMode = .singlePageContinuous
    return pdf
  }
  func updateUIView(_ view: PDFView, context: Context) {}
}

enum ShelfFilter: String, CaseIterable, Identifiable {
  case all = "Все книги"
  case recent = "Читаю"
  case illustrated = "С иллюстрациями"
  case plain = "Без декораций"
  #if targetEnvironment(macCatalyst)
    case apple = "Apple Books"
  #endif
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .all: return "books.vertical"
    case .recent: return "book"
    case .illustrated: return "theatermasks"
    case .plain: return "doc.text"
    #if targetEnvironment(macCatalyst)
      case .apple: return "book.closed.fill"
    #endif
    }
  }
}

struct Shelf: View {
  @EnvironmentObject private var cloud: CloudLibrary
  @State private var showCloud = false
  let books: [ShelfBook]
  let resume: String
  let busy: Bool
  let select: (ShelfBook, Bool) -> Void
  let add: () -> Void
  let settings: () -> Void
  let drop: ([URL]) -> Void
  @State private var filter = ShelfFilter.all
  @State private var query = ""
  @State private var external = [ShelfBook]()
  @State private var issue = ""
  @State private var loading = false
  @State private var pdfOnly = false
  @State private var targeted = false
  private var fromBooks: Bool {
    #if targetEnvironment(macCatalyst)
      return filter == .apple
    #else
      return false
    #endif
  }
  private var filtered: [ShelfBook] {
    var list = fromBooks ? external : books
    switch filter {
    case .all: break
    case .recent: list = list.filter { $0.progress != nil }
    case .illustrated: list = list.filter(\.animated)
    case .plain: list = list.filter { !$0.animated }
    #if targetEnvironment(macCatalyst)
      case .apple: list = list.filter { $0.pdf == pdfOnly }
    #endif
    }
    return list.filter {
      query.isEmpty || ($0.title + " " + $0.author).localizedCaseInsensitiveContains(query)
    }
    .sorted { a, b in
      if (a.id == resume) != (b.id == resume) { return a.id == resume }
      return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
  }

  private func refresh() {
    #if targetEnvironment(macCatalyst)
      loading = true
      external = []
      issue = ""
      Task {
        defer { loading = false }
        do {
          external = try await Task.detached(priority: .userInitiated) {
            try ShelfBook.appleBooks()
          }.value
        } catch {
          issue =
            "Каталог недоступен. Добавьте незашифрованный EPUB кнопкой «+» или перетащите его на полку."
        }
      }
    #endif
  }

  private func sidebar(_ small: Bool) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Image(systemName: "magnifyingglass")
        TextField("Поиск", text: $query).textFieldStyle(.plain).foregroundStyle(.primary)
      }.padding(9).background(.black.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 22)
      Text("Библиотека").font(.subheadline.bold()).foregroundStyle(.secondary).padding(
        .horizontal, 10)
      ForEach(ShelfFilter.allCases) { option in
        Button {
          filter = option
        } label: {
          HStack(spacing: 10) {
            Image(systemName: option.icon).frame(width: 21)
            Text(option.rawValue).lineLimit(1).minimumScaleFactor(0.78)
            Spacer(minLength: 0)
          }.padding(.horizontal, 10).frame(height: 37)
            .foregroundStyle(filter == option ? Color.pink : Color.primary)
            .background(
              filter == option ? Color.black.opacity(0.065) : .clear,
              in: RoundedRectangle(cornerRadius: 9))
        }
      }
      Spacer()
      Divider()
      Button(action: settings) { Label("Настройки", systemImage: "gearshape").padding(10) }
    }.buttonStyle(.plain).padding(small ? 10 : 15).padding(.top, 23)
      .frame(width: small ? 183 : 216).background(Color(uiColor: .secondarySystemBackground))
  }

  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width >= 500 && geo.size.height > 380
      let small = geo.size.width < 720
      HStack(spacing: 0) {
        if wide { sidebar(small) }
        VStack(spacing: 0) {
          HStack(spacing: 14) {
            if !wide {
              Menu {
                Picker("Раздел", selection: $filter) {
                  ForEach(ShelfFilter.allCases) { option in
                    Label(option.rawValue, systemImage: option.icon).tag(option)
                  }
                }
              } label: {
                Image(systemName: "sidebar.left").font(.title3)
              }
              .accessibilityLabel("Разделы")
            }
            Text(filter.rawValue).font(.system(size: wide ? 36 : 26, weight: .bold, design: .serif))
              .minimumScaleFactor(0.6).lineLimit(1)
            Spacer()
            if busy || loading { ProgressView().controlSize(.small) }
            if fromBooks {
              Button(action: refresh) { Image(systemName: "arrow.clockwise") }.disabled(loading)
                .accessibilityLabel("Обновить")
            }
            Button {
              showCloud = true
            } label: {
              Image(
                systemName: (!cloud.issue.isEmpty || !cloud.historyError.isEmpty)
                  ? "exclamationmark.icloud"
                  : cloud.working
                    ? "arrow.triangle.2.circlepath.icloud"
                    : cloud.connected ? "checkmark.icloud" : "icloud"
              )
              .font(.title3).frame(width: 36, height: 36)
            }.accessibilityLabel("Издания с Mac · iCloud Drive").help("Издания в iCloud Drive")
              .sheet(isPresented: $showCloud) { CloudPanel() }
            Button(action: add) {
              Image(systemName: "plus").font(.title3).frame(width: 36, height: 36).background(
                .quaternary, in: Circle())
            }
            .accessibilityLabel("Добавить EPUB").help("Добавить EPUB").keyboardShortcut("o")
            if !wide {
              Button(action: settings) { Image(systemName: "gearshape").font(.title3) }
                .accessibilityLabel("Настройки")
            }
          }.padding(.bottom, 15)
          if !wide {
            HStack {
              Image(systemName: "magnifyingglass")
              TextField("Название или автор", text: $query).textFieldStyle(.plain)
            }
            .padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 10)).padding(
              .bottom, 15)
          }
          if fromBooks {
            Picker("Формат", selection: $pdfOnly) {
              Text("EPUB · \(external.filter{!$0.pdf}.count)").tag(false)
              Text("PDF · \(external.filter(\.pdf).count)").tag(true)
            }.pickerStyle(.segmented).frame(maxWidth: 320).padding(.bottom, 12)
            Text("Локальные книги с этого Mac. При открытии EPUB на полке появится копия.").font(
              .footnote
            ).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
          }
          #if !targetEnvironment(macCatalyst)
            if !cloud.connected && filter == .all && query.isEmpty
              && geo.size.height > 440
            {
              Button {
                showCloud = true
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: "icloud.and.arrow.down").font(.title2)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(
                      cloud.entries.isEmpty
                        ? "Подключить издания с Mac" : "Получать обновления с Mac"
                    ).font(.subheadline.bold())
                    Text("iCloud Drive → Бумажный театр").font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Image(systemName: "chevron.right").font(.caption)
                }.padding(14).background(
                  Color.pink.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
              }.padding(.top, 6)
            } else if cloud.working || !cloud.issue.isEmpty {
              Text(cloud.issue.isEmpty ? cloud.status : cloud.issue).font(.caption)
                .foregroundStyle(.secondary).lineLimit(2)
            }
          #endif
          let results = filtered
          if results.isEmpty && !loading {
            ContentUnavailableView {
              Label(
                query.isEmpty ? "Здесь пока нет книг" : "Ничего не найдено",
                systemImage: "books.vertical")
            } description: {
              Text(issue.isEmpty ? "Добавьте EPUB или выберите другой раздел." : issue)
            } actions: {
              Button("Добавить EPUB", action: add)
            }
          } else {
            ScrollView {
              LazyVGrid(
                columns: [
                  GridItem(.adaptive(minimum: small ? 124 : 157, maximum: 196), spacing: 24)
                ], alignment: .leading, spacing: 33
              ) {
                ForEach(results) { book in
                  VStack(spacing: 9) {
                    Button {
                      select(book, false)
                    } label: {
                      BookJacket(book: book)
                    }
                    .buttonStyle(.plain).accessibilityLabel(book.title + " · " + book.author)
                    HStack(spacing: 6) {
                      if book.animated {
                        Image(systemName: "theatermasks.fill").foregroundStyle(.pink)
                          .accessibilityLabel("Бумажный театр")
                      }
                      if book.external != nil {
                        Text(book.pdf ? "PDF" : "EPUB")
                      } else if let percent = book.progress {
                        Text("\(percent)%")
                      } else {
                        Text("НОВАЯ").font(.system(size: 10, weight: .bold)).padding(.horizontal, 6)
                          .padding(.vertical, 3).background(Color.blue, in: Capsule())
                          .foregroundStyle(.white)
                      }
                      Spacer()
                      Menu {
                        Button("Открыть") { select(book, false) }
                        #if targetEnvironment(macCatalyst)
                          if book.external == nil, book.animated, Edition.published(book.id) != nil
                          {
                            Button("Галерея черновика…") { select(book, true) }
                          }
                          if !book.pdf && (!book.animated || Edition.published(book.id) == nil) {
                            Button {
                              select(book, true)
                            } label: {
                              Label("Мастерская…", systemImage: "wand.and.stars")
                            }
                          }
                        #endif
                      } label: {
                        Image(systemName: "ellipsis").font(.headline).frame(width: 30, height: 26)
                          .contentShape(Rectangle())
                      }
                      .menuStyle(.button).buttonStyle(.plain).accessibilityLabel(
                        "Действия с книгой")
                    }.foregroundStyle(.secondary).font(.caption)
                    if let style = book.cloudStyle {
                      VStack(alignment: .leading, spacing: 3) {
                        Text(style).font(.subheadline.weight(.medium)).lineLimit(2)
                        Label(
                          "\(book.cloudCount ?? 0) илл. · Офлайн", systemImage: "checkmark.icloud"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                      }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                  }
                }
              }.padding(.horizontal, 6).padding(.vertical, 28)
            }.scrollIndicators(.hidden)
          }
        }.padding(.horizontal, small ? 18 : 36).padding(.top, wide ? 34 : 16).frame(
          maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }.disabled(busy)
        .onChange(of: filter) { _, _ in
          query = ""
          pdfOnly = false
          if fromBooks { refresh() }
        }
        .background(Color.white)
        .overlay {
          if targeted {
            RoundedRectangle(cornerRadius: 18).stroke(Color.pink, lineWidth: 3).padding(6)
          }
        }
        .dropDestination(for: URL.self) { files, _ in
          let epubs = files.filter { $0.pathExtension.lowercased() == "epub" }
          guard !epubs.isEmpty, !busy else { return false }
          drop(epubs)
          return true
        } isTargeted: {
          targeted = $0
        }
    }.tint(.pink)
  }
}

extension ShelfBook {
  var progress: Int? {
    guard chapters > 0, let data = UserDefaults.standard.data(forKey: id + ".place"),
      let place = try? JSONDecoder().decode(Place.self, from: data), place.chapter >= 0
    else { return nil }
    let percent = UserDefaults.standard.integer(forKey: id + ".percent")
    return percent > 0 ? percent : max(1, min(99, place.chapter * 100 / chapters))
  }
}

private struct BookJacket: View {
  let book: ShelfBook
  @State private var image: UIImage?
  var body: some View {
    let colors: [Color] = [.blue, .teal, .indigo, .brown, .purple, .red]
    let color =
      book.id == "anna"
      ? Color(red: 0.035, green: 0.37, blue: 0.77)
      : colors[book.title.utf8.reduce(0) { ($0 + Int($1)) % colors.count }]
    Rectangle().fill(.clear).aspectRatio(0.68, contentMode: .fit).overlay {
      ZStack {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          color.overlay(
            LinearGradient(
              colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom))
          Rectangle().stroke(.white.opacity(0.36), lineWidth: 0.75).padding(10)
          VStack {
            Text(book.title).font(.system(size: 23, weight: .semibold, design: .rounded))
              .foregroundStyle(.white).lineLimit(5).minimumScaleFactor(0.45)
            Spacer(minLength: 6)
            Text(book.author).font(.system(size: 17, weight: .medium)).lineLimit(3)
              .minimumScaleFactor(0.55).foregroundStyle(.white.opacity(0.72))
          }.multilineTextAlignment(.center).padding(.horizontal, 17).padding(.vertical, 34)
        }
      }
    }.overlay(alignment: .leading) {
      LinearGradient(
        colors: [.black.opacity(0.68), .white.opacity(0.18), .black.opacity(0.28), .clear],
        startPoint: .leading, endPoint: .trailing
      ).frame(width: 10)
    }.clipShape(RoundedRectangle(cornerRadius: 3))
      .shadow(color: .black.opacity(0.23), radius: 9, x: 4, y: 8)
      .task(id: book.id) {
        guard book.external == nil else { return }
        let path = BookFiles.cover(book.id).path
        image = UIImage(contentsOfFile: path)
      }
  }
}

struct BookSearch: View {
  let book: Novel
  let choose: (Place) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var hits = [Hit]()
  @FocusState private var focused: Bool
  private struct Hit: Identifiable {
    let id: Place
    let text: String
  }
  var body: some View {
    NavigationStack {
      List {
        if let jump = book.chapterJump(query) {
          Button {
            choose(jump)
            dismiss()
          } label: {
            Label(
              "Перейти · "
                + book.chapters[jump.chapter].label(at: jump.chapter, includingPart: true),
              systemImage: "book")
          }
        }
        ForEach(hits) { hit in
          Button {
            choose(hit.id)
            dismiss()
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(book.chapters[hit.id.chapter].label(at: hit.id.chapter, includingPart: true))
                .font(.headline)
              Text(hit.text).font(.body).foregroundStyle(.secondary).lineLimit(3)
            }
          }
        }
      }
      .navigationTitle("Поиск по книге")
      .safeAreaInset(edge: .top, spacing: 0) {
        TextField("Слово, фраза или номер главы", text: $query).textFieldStyle(.roundedBorder)
          .focused($focused).padding().background(Color.white)
      }
      .onAppear { focused = true }
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(Color.white, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .toolbarColorScheme(.light, for: .navigationBar)
      .toolbar { Button("Готово") { dismiss() } }
      .overlay {
        if !query.isEmpty && hits.isEmpty && book.chapterJump(query) == nil {
          ContentUnavailableView.search(text: query)
        }
      }
      .task(id: query) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
          hits = []
          return
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .userInitiated) {
          var found = [Hit]()
          for (i, c) in book.chapters.enumerated() {
            let heading = ChapterHeading(c.title)
            let text = (heading.text + "\n" + c.text) as NSString
            var start = 0
            while start < text.length {
              let match = text.range(
                of: term, options: [.caseInsensitive, .diacriticInsensitive],
                range: NSRange(location: start, length: text.length - start))
              guard match.location != NSNotFound, match.length > 0 else { break }
              let left = max(0, match.location - 40)
              found.append(
                Hit(
                  id: Place(chapter: i, offset: heading.sourceOffset(match.location)),
                  text: text.substring(
                    with: NSRange(location: left, length: min(160, text.length - left)))))
              if found.count >= 150 { return found }
              start = NSMaxRange(match)
            }
          }
          return found
        }.value
        if !Task.isCancelled { hits = result }
      }
    }
  }
}
