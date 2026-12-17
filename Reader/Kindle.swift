import Foundation

enum Kindle {
  static func address(_ input: String) -> String? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = value.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[1].lowercased() == "kindle.com",
      (1...64).contains(parts[0].count), !parts[0].hasPrefix("."),
      !parts[0].hasSuffix("."), !parts[0].contains(".."),
      parts[0].utf8.allSatisfy({ byte in
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
          || "._+-".utf8.contains(byte)
      })
    else { return nil }
    return parts[0] + "@kindle.com"
  }

  struct Delivery: Identifiable {
    let id = UUID()
    private let attachment: NumberedEPUB.Attachment
    var url: URL { attachment.url }
    let title: String
    let recipient: String

    init(url: URL, title: String, recipient: String) throws {
      guard let valid = Kindle.address(recipient), url.isFileURL,
        url.pathExtension.lowercased() == "epub",
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0
      else { throw BookError.invalid }
      guard size <= 50_000_000 else { throw DeliveryError.tooLarge }
      attachment = try NumberedEPUB.Attachment(url)
      guard let finalSize = try attachment.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        finalSize <= 50_000_000
      else { throw DeliveryError.tooLarge }
      self.title = title.components(separatedBy: .newlines).joined(separator: " ")
      self.recipient = valid
    }
  }

  enum DeliveryError: LocalizedError {
    case tooLarge, mail, denied, noAccounts, senderUnavailable(String)
    var errorDescription: String? {
      switch self {
      case .tooLarge:
        return "Файл больше 50 МБ. Используйте сайт Send to Kindle."
      case .denied:
        return
          "Mac запретил управление Почтой. Откройте «Системные настройки → Конфиденциальность и безопасность → Автоматизация» и разрешите «Бумажному театру» управлять Почтой."
      case .noAccounts:
        return "В Почте нет активной учётной записи. Добавьте её в приложении «Почта»."
      case .senderUnavailable(let address):
        return
          "Письмо не отправлено. В Почте на Mac недоступен отправитель \(address). Добавьте учётную запись в «Почта → Добавить учётную запись…» или выберите другой разрешённый адрес в настройках Kindle."
      case .mail:
        return
          "Проверьте исходящие в Почте и разрешение управления Почтой в настройках Mac. Можно также воспользоваться кнопкой «Поделиться» в настройках Kindle."
      }
    }
  }

  #if targetEnvironment(macCatalyst) || os(macOS)
    // Script arguments are Apple event descriptors. Never evaluate book metadata as code.
    static let script = """
      on deliver(filePath, recipientAddress, bookTitle, senderAddress)
        set bookFile to (POSIX file filePath) as alias
        tell application id "com.apple.mail"
          set letter to make new outgoing message with properties {subject:bookTitle, content:return, visible:false}
          if senderAddress is not "" then
            set sender of letter to senderAddress
            set actualSender to sender of letter
            if actualSender is missing value then return false
            if (extract address from actualSender) is not senderAddress then return false
          end if
          tell letter
            make new to recipient at end of to recipients with properties {address:recipientAddress}
            tell content to make new attachment with properties {file name:bookFile} at after last paragraph
          end tell
          return send letter
        end tell
      end deliver
      """

    static func request(_ delivery: Delivery, sender: String) -> NSAppleEventDescriptor {
      // AppleScript subroutine event 'ascr' / 'psbr', 'snam' and direct parameter '----'.
      let event = NSAppleEventDescriptor(
        eventClass: 0x6173_6372, eventID: 0x7073_6272, targetDescriptor: nil,
        returnID: -1, transactionID: 0)
      event.setParam(NSAppleEventDescriptor(string: "deliver"), forKeyword: 0x736e_616d)
      let args = NSAppleEventDescriptor.list()
      for value in [delivery.url.path, delivery.recipient, delivery.title, sender] {
        args.insert(NSAppleEventDescriptor(string: value), at: 0)
      }
      event.setParam(args, forKeyword: 0x2d2d_2d2d)
      return event
    }

    static func checkPermission(_ error: NSDictionary?) throws {
      if let error {
        let code = (error["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue
        if code == -1743 || code == -1744 { throw DeliveryError.denied }
        throw DeliveryError.mail
      }
    }
    static let senderScript = """
      tell application id "com.apple.mail"
        set mailAddresses to {}
        repeat with mailAccount in (every account whose enabled is true)
          set mailAddresses to mailAddresses & (email addresses of mailAccount)
        end repeat
        return mailAddresses
      end tell
      """

    @MainActor static func senders() throws -> [String] {
      var error: NSDictionary?
      guard let probe = NSAppleScript(source: senderScript)
      else { throw DeliveryError.mail }
      let result = probe.executeAndReturnError(&error)
      try checkPermission(error)
      let addresses = (0..<result.numberOfItems).compactMap { result.atIndex($0 + 1)?.stringValue }
        .filter { $0.contains("@") && !$0.contains(where: \.isWhitespace) }
      guard !addresses.isEmpty else { throw DeliveryError.noAccounts }
      return Set(addresses).sorted()
    }

    static func resolve(_ requested: String, in addresses: [String]) throws -> String {
      guard !requested.isEmpty else { return "" }
      guard
        let match = addresses.first(where: { $0.caseInsensitiveCompare(requested) == .orderedSame })
      else { throw DeliveryError.senderUnavailable(requested) }
      return match
    }

    @MainActor static func submit(_ delivery: Delivery, sender: String) throws {
      let address = try resolve(sender, in: senders())
      var error: NSDictionary?
      guard let script = NSAppleScript(source: script) else { throw DeliveryError.mail }
      let result = withExtendedLifetime(delivery) {
        script.executeAppleEvent(request(delivery, sender: address), error: &error)
      }
      try checkPermission(error)
      guard result.booleanValue
      else { throw DeliveryError.mail }
    }
  #endif
}

#if canImport(UIKit)
  import SwiftUI
  import UniformTypeIdentifiers

  private struct SharedEPUB: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
      DataRepresentation(exportedContentType: UTType(filenameExtension: "epub") ?? .data) {
        try NumberedEPUB.data(from: $0.url)
      }.suggestedFileName { $0.url.lastPathComponent }
    }
  }

  #if !targetEnvironment(macCatalyst)
    import MessageUI

    struct KindleComposer: UIViewControllerRepresentable {
      let delivery: Kindle.Delivery
      let attachment: Data
      let finish: (MFMailComposeResult) -> Void

      func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

      func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([delivery.recipient])
        mail.setSubject(delivery.title)
        mail.addAttachmentData(
          attachment, mimeType: "application/epub+zip",
          fileName: delivery.url.lastPathComponent)
        return mail
      }

      func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

      final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let finish: (MFMailComposeResult) -> Void
        init(finish: @escaping (MFMailComposeResult) -> Void) { self.finish = finish }
        func mailComposeController(
          _ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult,
          error: Error?
        ) { finish(result) }
      }
    }
  #endif

  struct KindleSettings: View {
    let url: URL
    let title: String
    @Binding var saved: String
    @AppStorage("kindleSender") private var savedSender = ""
    @AppStorage("kindleUsesGmail") private var gmail = false
    @State private var sender = ""
    @State private var accounts = [String]()
    @State private var input = ""
    @State private var mailStatus = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      NavigationStack {
        Form {
          CloudSection()
          #if targetEnvironment(macCatalyst)
            CodexSettings()
          #endif
          Section {
            Text("Получатель Kindle").font(.caption).foregroundStyle(.secondary)
            TextField("имя@kindle.com", text: $input)
              .keyboardType(.emailAddress).textInputAutocapitalization(.never)
              .autocorrectionDisabled()
            if !input.isEmpty && Kindle.address(input) == nil {
              Text("Введите один адрес с окончанием @kindle.com.").foregroundStyle(.red)
            }
            #if targetEnvironment(macCatalyst)
              Picker("Отправлять через", selection: $gmail) {
                Text("Почта на Mac").tag(false)
                Text("Gmail").tag(true)
              }.pickerStyle(.segmented)
              if gmail {
                GmailSettings()
              } else {
                Text("Отправитель в Почте на Mac").font(.caption).foregroundStyle(.secondary)
                TextField("Отправитель в Почте на Mac", text: $sender)
                  .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                  .autocorrectionDisabled()
                Button("Показать отправителей из Почты") {
                  do {
                    accounts = try Kindle.senders()
                    mailStatus = "Выберите адрес, который разрешён в Amazon."
                  } catch {
                    accounts = []
                    mailStatus = error.localizedDescription
                  }
                }
                if !mailStatus.isEmpty { Text(mailStatus).font(.callout) }
                ForEach(accounts, id: \.self) { account in
                  Button {
                    sender = account
                  } label: {
                    Label(
                      account,
                      systemImage: sender.caseInsensitiveCompare(account) == .orderedSame
                        ? "checkmark.circle.fill" : "circle")
                  }
                }
                if !accounts.isEmpty && !sender.isEmpty
                  && (try? Kindle.resolve(sender, in: accounts)) == nil
                {
                  Text(
                    "Добавьте этот адрес в Почту на Mac. Отправка с другого адреса автоматически не выполняется."
                  ).foregroundStyle(.orange)
                }
              }
            #endif
            Link(
              "Настройки документов Amazon", destination: URL(string: "https://www.amazon.com/myk")!
            )
          } header: {
            Text("Send to Kindle · Адрес Kindle")
          } footer: {
            Text(
              "В Amazon откройте Preferences → Personal Document Settings. Скопируйте адрес Kindle и добавьте адрес отправителя в список разрешённых. Адрес Kindle сохранится на этом устройстве."
            )
          }
          Section {
            ShareLink(item: SharedEPUB(url: url), preview: SharePreview(title)) {
              Label("Поделиться EPUB", systemImage: "square.and.arrow.up")
            }
            Link(
              "Send to Kindle в браузере",
              destination: URL(string: "https://www.amazon.com/sendtokindle")!)
          } header: {
            Text(title)
          } footer: {
            #if targetEnvironment(macCatalyst)
              Text(
                gmail
                  ? "Письмо отправит аккаунт, выбранный при входе в Google. Разрешите этот Gmail в Amazon."
                  : "Если отправитель не указан, Почта выберет его автоматически. Ошибка Amazon E014 означает, что адрес отправителя нужно добавить в Approved Personal Document Email List."
              )
            #else
              Text(
                "После сохранения кнопка Send to Kindle подготовит письмо в Почте. Подтвердите отправку или выберите Kindle через «Поделиться EPUB»."
              )
            #endif
          }
          if !saved.isEmpty {
            Button("Забыть адрес", role: .destructive) {
              saved = ""
              savedSender = ""
              dismiss()
            }
          }
        }
        .navigationTitle("Настройки")
        .toolbarBackground(Color.white, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.light, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button(input == saved && sender == savedSender ? "Готово" : "Сохранить") {
              savedSender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
              if input == saved {
                dismiss()
                return
              }
              guard let address = Kindle.address(input) else { return }
              saved = address
              dismiss()
            }.disabled(input != saved && Kindle.address(input) == nil)
          }
        }
      }
      .onAppear {
        input = saved
        sender = savedSender
      }
    }
  }
#endif
