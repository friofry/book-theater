#if targetEnvironment(macCatalyst) || os(macOS)
  import CryptoKit
  import Foundation
  import Network
  import Security

  extension Data {
    fileprivate var url64: String {
      base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
  }

  enum Gmail {
    static let scope = "https://www.googleapis.com/auth/gmail.send"
    enum Failure: LocalizedError {
      case client, denied, listener, expired, storage, size, server(Int), uncertain
      var errorDescription: String? {
        switch self {
        case .client: return "Выберите JSON клиента Google типа Desktop app."
        case .denied: return "Вход не завершён. Разрешите только отправку почты в Google."
        case .listener: return "Не удалось завершить вход через браузер. Повторите попытку."
        case .expired: return "Войдите в Google заново в настройках Kindle."
        case .storage: return "Связка ключей недоступна. Проверьте разрешения приложения."
        case .size:
          return "Для Gmail выберите EPUB меньше 25 МБ или используйте сайт Send to Kindle."
        case .server(let status):
          return
            "Gmail отклонил отправку (HTTP \(status)). Проверьте разрешение на отправку и доступ к Gmail API."
        case .uncertain:
          return "Нет подтверждения от Gmail. Перед повтором проверьте «Отправленные» в Gmail."
        }
      }
    }

    struct Client: Codable {
      let client_id: String
      let client_secret: String

      static func read(_ data: Data) throws -> Client {
        struct Export: Decodable { let installed: Client }
        guard data.count <= 65536,
          let client = try? JSONDecoder().decode(Export.self, from: data).installed,
          client.client_id.hasSuffix(".apps.googleusercontent.com"), !client.client_secret.isEmpty
        else { throw Failure.client }
        return client
      }
    }

    struct Account: Codable {
      let client: Client
      let refresh: String
    }

    struct Login {
      let client: Client
      let state = UUID().uuidString
      let verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).url64 }
      let redirect: String

      var authorization: URL {
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).url64
        url.queryItems = [
          "client_id": client.client_id, "response_type": "code", "redirect_uri": redirect,
          "scope": Gmail.scope, "state": state, "code_challenge_method": "S256",
          "code_challenge": challenge, "access_type": "offline", "prompt": "select_account consent",
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
      }

      func code(_ target: String) throws -> String {
        guard target.hasPrefix("/?"), let url = URLComponents(string: target),
          let fields = url.queryItems,
          fields.filter({ $0.name == "state" }).map(\.value) == [state],
          !fields.contains(where: { $0.name == "error" }),
          let code = fields.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw Failure.denied }
        return code
      }

      func exchange(_ code: String) async throws -> Account {
        let token = try await Gmail.token(
          client,
          [
            "code": code, "code_verifier": verifier, "grant_type": "authorization_code",
            "redirect_uri": redirect,
          ])
        guard let refresh = token.refresh_token, !refresh.isEmpty else { throw Failure.denied }
        return Account(client: client, refresh: refresh)
      }
    }

    private struct Token: Decodable {
      let access_token: String
      let refresh_token: String?
      let scope: String
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
      func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
      ) { completionHandler(nil) }
    }
    private static let session = URLSession(
      configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private static func token(_ client: Client, _ fields: [String: String]) async throws -> Token {
      var form = URLComponents()
      form.queryItems =
        (fields.merging(["client_id": client.client_id, "client_secret": client.client_secret]) {
          _, new in new
        })
        .map { URLQueryItem(name: $0.key, value: $0.value) }
      var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
      req.httpMethod = "POST"
      req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      req.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(
        using: .utf8)
      let (bytes, response) = try await session.data(for: req)
      guard (response as? HTTPURLResponse)?.statusCode == 200,
        let result = try? JSONDecoder().decode(Token.self, from: bytes),
        result.scope == scope, !result.access_token.isEmpty
      else { throw Failure.expired }
      return result
    }

    // Keep all book metadata outside the RFC 5322 header syntax.
    static func message(_ job: Kindle.Delivery) throws -> Data {
      let file = try Data(contentsOf: job.url, options: .mappedIfSafe)
      guard file.count < 25_000_000 else { throw Failure.size }
      let title = String(job.title.prefix(100))
      let name = title.isEmpty ? "Book" : title
      let boundary = "paper-\(UUID().uuidString)"
      let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
      let filename =
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        .addingPercentEncoding(withAllowedCharacters: safe) ?? "Book"
      var words = [String]()
      var part = ""
      for char in name.unicodeScalars {
        if part.utf8.count + char.utf8.count > 42 {
          words.append(part)
          part = ""
        }
        part.unicodeScalars.append(char)
      }
      words.append(part)
      let subject = words.map { "=?UTF-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }.joined(
        separator: "\r\n ")
      let header = [
        "To: \(job.recipient)", "Subject: \(subject)", "MIME-Version: 1.0",
        "Content-Type: multipart/mixed; boundary=\"\(boundary)\"", "",
        "--\(boundary)", "Content-Type: text/plain; charset=UTF-8", "", "",
        "--\(boundary)", "Content-Type: application/epub+zip",
        "Content-Disposition: attachment; filename*=UTF-8''\(filename).epub",
        "Content-Transfer-Encoding: base64", "", "",
      ].joined(separator: "\r\n")
      var result = Data(header.utf8)
      result.append(
        file.base64EncodedData(options: [
          .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
        ]))
      result.append(Data("\r\n--\(boundary)--\r\n".utf8))
      return result
    }

    static func send(_ delivery: Kindle.Delivery, account: Account) async throws {
      let bytes = try message(delivery)
      let auth = try await token(
        account.client, ["grant_type": "refresh_token", "refresh_token": account.refresh])
      var req = URLRequest(
        url: URL(
          string:
            "https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=media")!
      )
      req.httpMethod = "POST"
      req.setValue("Bearer \(auth.access_token)", forHTTPHeaderField: "Authorization")
      req.setValue("message/rfc822", forHTTPHeaderField: "Content-Type")
      let result: (Data, URLResponse)
      do { result = try await session.upload(for: req, from: bytes) } catch {
        throw Failure.uncertain
      }
      let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
      if status == 401 { throw Failure.expired }
      guard (200..<300).contains(status) else { throw Failure.server(status) }
      struct Receipt: Decodable { let id: String }
      guard let receipt = try? JSONDecoder().decode(Receipt.self, from: result.0),
        !receipt.id.isEmpty
      else { throw Failure.uncertain }
    }
  }
#endif

#if targetEnvironment(macCatalyst) || os(macOS)
  // One temporary browser callback, bound only to IPv4 loopback. The OAuth
  // authorization code is exchanged after validating state, never shown or logged.
  @MainActor final class GoogleCallback {
    private var listener: NWListener?
    private var completion: CheckedContinuation<(Gmail.Login, String), Error>?
    private var timeout: DispatchWorkItem?
    private var pending: Gmail.Login?

    func authenticate(_ client: Gmail.Client, open: @escaping (URL) -> Void) async throws
      -> Gmail.Account
    {
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      let server = try NWListener(using: params)
      listener = server
      let (login, code) = try await withCheckedThrowingContinuation { continuation in
        completion = continuation
        server.stateUpdateHandler = { [weak self, weak server] state in
          MainActor.assumeIsolated {
            guard let self, let server, self.listener === server else { return }
            switch state {
            case .ready:
              guard let port = server.port else {
                self.cancel()
                return
              }
              let login = Gmail.Login(
                client: client, redirect: "http://127.0.0.1:\(port.rawValue)/")
              self.pending = login
              open(login.authorization)
            case .failed: self.cancel()
            default: break
            }
          }
        }
        server.newConnectionHandler = { [weak self] connection in
          MainActor.assumeIsolated {
            guard let self, let login = self.pending else {
              connection.cancel()
              return
            }
            self.accept(connection, login: login)
          }
        }
        server.start(queue: .main)
        let timer = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timer)
      }
      return try await login.exchange(code)
    }

    func cancel() { finish(.failure(Gmail.Failure.listener)) }

    private func finish(_ result: Result<(Gmail.Login, String), Error>) {
      pending = nil
      timeout?.cancel()
      timeout = nil
      listener?.cancel()
      listener = nil
      completion?.resume(with: result)
      completion = nil
    }

    private func accept(_ connection: NWConnection, login: Gmail.Login) {
      connection.start(queue: .main)
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { connection.cancel() }
      receive(connection, login: login, data: Data())
    }

    private func receive(_ connection: NWConnection, login: Gmail.Login, data: Data) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
        [weak self] bytes, _, done, error in
        MainActor.assumeIsolated {
          guard let self, self.completion != nil, let bytes, data.count + bytes.count <= 16384,
            error == nil
          else {
            connection.cancel()
            return
          }
          let input = data + bytes
          guard let end = input.range(of: Data("\r\n".utf8)) else {
            if !done {
              self.receive(connection, login: login, data: input)
            } else {
              connection.cancel()
            }
            return
          }
          let line = String(decoding: input[..<end.lowerBound], as: UTF8.self).split(separator: " ")
          guard line.count == 3, line[0] == "GET", let url = URLComponents(string: String(line[1])),
            url.queryItems?.contains(where: { $0.name == "state" && $0.value == login.state })
              == true
          else {
            connection.cancel()
            return
          }
          let response =
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nВернитесь в «Бумажный театр». Это окно можно закрыть."
          connection.send(
            content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() }
          )
          self.finish(Result { (login, try login.code(String(line[1]))) })
        }
      }
    }
  }

  @MainActor enum GmailStore {
    private static var session: Gmail.Account?
    static var temporary: Bool { session != nil }
    private static var query: [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "org.papertheatre.reader.gmail.send",
        kSecAttrAccount as String: "kindle",
      ]
    }

    static func read() -> Gmail.Account? {
      if let session { return session }
      var q = query
      q[kSecReturnData as String] = true
      var result: CFTypeRef?
      guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
        let data = result as? Data
      else { return nil }
      return try? JSONDecoder().decode(Gmail.Account.self, from: data)
    }

    static func save(_ account: Gmail.Account) throws {
      let value = [kSecValueData as String: try JSONEncoder().encode(account)]
      var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
      if status == errSecItemNotFound {
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = value[kSecValueData as String]
        status = SecItemAdd(entry as CFDictionary, nil)
      }
      // Locally ad-hoc signed Catalyst builds can lack keychain entitlements.
      // Never put credentials in preferences or silently reuse an older grant.
      if status == errSecMissingEntitlement {
        session = account
      } else if status == errSecSuccess {
        session = nil
      } else {
        throw Gmail.Failure.storage
      }
    }

    static func forget() throws {
      let status = SecItemDelete(query as CFDictionary)
      guard
        status == errSecSuccess || status == errSecItemNotFound
          || (status == errSecMissingEntitlement && session != nil)
      else { throw Gmail.Failure.storage }
      session = nil
    }
  }
#endif

#if targetEnvironment(macCatalyst)
  import SwiftUI
  import UniformTypeIdentifiers

  struct GmailSettings: View {
    @Environment(\.openURL) private var openURL
    @State private var callback: GoogleCallback?
    @State private var client: Gmail.Client?
    @State private var picking = false
    @State private var connected = false
    @State private var status = ""

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        if connected {
          Label(
            GmailStore.temporary ? "Gmail подключён до выхода из приложения" : "Gmail подключён",
            systemImage: "checkmark.circle.fill"
          ).foregroundStyle(.green)
        }
        if let callback {
          HStack {
            ProgressView().controlSize(.small)
            Text("Завершите вход в браузере")
            Spacer()
            Button("Отменить") {
              callback.cancel()
              self.callback = nil
            }
          }
        } else {
          if client == nil {
            Button("Войти через Google…") { picking = true }
              .buttonStyle(.borderedProminent)
            Text(
              "При первом входе выберите JSON клиента Desktop app. Затем Google откроется в браузере."
            )
            .font(.callout)
            DisclosureGroup("Как получить файл один раз") {
              Text("1. В отдельном проекте Google Cloud включите Gmail API.")
              Link(
                "Открыть Gmail API",
                destination: URL(
                  string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!)
              Text(
                "2. В Google Auth Platform укажите название приложения, аудиторию External и добавьте свой Gmail в Test users. В Data Access выберите только gmail.send."
              )
              Link(
                "Настроить доступ",
                destination: URL(string: "https://console.cloud.google.com/auth/overview")!)
              Text("3. В Clients создайте Desktop app и скачайте JSON. Файл остаётся на этом Mac.")
              Link(
                "Создать OAuth-клиент",
                destination: URL(string: "https://console.cloud.google.com/auth/clients")!)
            }
          } else {
            Button(connected ? "Сменить аккаунт Google" : "Войти через Google") {
              if let client { start(client) }
            }
            if connected {
              Button("Отключить Gmail на этом Mac", role: .destructive) {
                do {
                  try GmailStore.forget()
                  connected = false
                  status = "Данные входа удалены с этого Mac."
                } catch { status = error.localizedDescription }
              }
              Link(
                "Управление доступом в Google",
                destination: URL(string: "https://myaccount.google.com/connections")!)
            } else {
              Button("Выбрать другой JSON…") { picking = true }
            }
          }
        }
        if !status.isEmpty { Text(status).font(.callout) }
        Text("Только отправка. Доступа к входящим нет. Ящик в Почте на Mac можно оставить выключенным.")
          .font(.footnote).foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .onAppear {
        if let account = GmailStore.read() {
          client = account.client
          connected = true
        } else if let file = Bundle.main.url(forResource: "GoogleDesktop", withExtension: "json") {
          client = try? Gmail.Client.read(Data(contentsOf: file))
        }
      }
      .onDisappear {
        callback?.cancel()
        callback = nil
      }
      .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
        do {
          let url = try result.get()
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65536
          else { throw Gmail.Failure.client }
          let imported = try Gmail.Client.read(Data(contentsOf: url))
          client = imported
          start(imported)
        } catch { status = error.localizedDescription }
      }
    }

    private func start(_ client: Gmail.Client) {
      let flow = GoogleCallback()
      callback = flow
      status = ""
      Task { @MainActor in
        defer { if callback === flow { callback = nil } }
        do {
          let account = try await flow.authenticate(client) { url in
            openURL(url) { accepted in if !accepted { flow.cancel() } }
          }
          guard callback === flow else { return }
          try GmailStore.save(account)
          connected = true
        } catch { if callback === flow { status = error.localizedDescription } }
      }
    }
  }
#endif
