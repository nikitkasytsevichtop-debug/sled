#if os(iOS)
    import Foundation
    import UIKit
    import Domain
    import Observation

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    private enum HTTP {
        static func session() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 300
            config.waitsForConnectivity = false
            return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        }
        static func request(_ url: String, bearer: String? = nil, form: [String: String]? = nil) -> URLRequest
        {
            var r = URLRequest(url: URL(string: url)!)
            if let bearer { r.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
            if let form {
                r.httpMethod = "POST"
                r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                r.httpBody = Data(OAuth.form(form).utf8)
            }
            return r
        }
        static func data(_ request: URLRequest) async throws -> Data {
            let session = session()
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            try Wire.check((response as? HTTPURLResponse)?.statusCode ?? 0)
            return data
        }
        static func grant(_ fields: [String: String]) async throws -> Grant {
            let data = try await data(request(OAuth.issuer + "/api/accounts/oauth/token", form: fields))
            return try JSONDecoder().decode(Grant.self, from: data)
        }
        static func catalog(_ token: String) async throws -> [Choice] {
            let data = try await data(request(OAuth.resource + "/models", bearer: token))
            return try Choice.catalog(data)
        }
        static func infer(_ data: Data, token: String) async throws -> Data {
            let session = session()
            defer { session.invalidateAndCancel() }
            var r = request(OAuth.resource + "/responses", bearer: token)
            r.httpMethod = "POST"
            r.httpBody = data
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: r)
            try Wire.check((response as? HTTPURLResponse)?.statusCode ?? 0)
            var stream = ResponseStream()
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if try stream.receive(line) { return try stream.finish() }
            }
            return try stream.finish()
        }
    }
    public struct SavedAccount: Identifiable, Sendable {
        public let id: String, label: String
    }
    public struct Destination: Equatable, Sendable {
        public let model: Choice, account: String
        fileprivate let generation: UUID
    }

    @MainActor @Observable public final class ChatService {
        public private(set) var busy = false
        public private(set) var sending = false
        public private(set) var status = ""
        public private(set) var models = [Choice]()
        public private(set) var selected: String?
        private var browser: Browser?
        public var waitingForLogin: Bool { browser != nil }
        @ObservationIgnored private var transfer: Task<Data, Error>?
        private var generation = UUID()
        private var store = Accounts()
        public init() {
            do {
                store = try SecureAccounts.read()
            } catch { status = "Разблокируйте устройство для доступа к Связке ключей." }
        }
        private var current: Registration? { store.active.flatMap { store.registrations[$0] } }
        public var activeID: String? { current?.client }
        public var accounts: [SavedAccount] {
            store.registrations.values.sorted { $0.number < $1.number }.map { r in
                SavedAccount(id: r.client, label: "\(r.email.isEmpty ? "ChatGPT":r.email) · \(r.number)")
            }
        }
        public var activeName: String? { accounts.first { $0.id == activeID }?.label }
        public var allowed: Bool { current?.credential?.permitted == true }
        public var destination: Destination? {
            guard allowed, let account = activeName, let model = models.first(where: { $0.slug == selected })
            else { return nil }
            return Destination(model: model, account: account, generation: generation)
        }
        public func select(_ slug: String) {
            guard !busy, !sending, let id = activeID, models.contains(where: { $0.slug == slug }) else {
                return
            }
            store.registrations[id]?.preferredModel = slug
            selected = slug
            generation = UUID()
            do { try SecureAccounts.write(store) } catch { status = "Не удалось сохранить выбор модели." }
        }
        public func cancelLogin() { browser?.cancel() }
        public func login(existing: String? = nil) async {
            guard !busy, !sending else { return }
            busy = true
            status = "Ожидаем вход в системном браузере"
            defer {
                busy = false
                browser = nil
            }
            do {
                store = try SecureAccounts.read()
                try SecureAccounts.write(store)
                guard existing == nil || existing.flatMap({ store.registrations[$0] }) != nil else {
                    throw OAuth.refused
                }
                guard
                    let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                        .first(where: { $0.activationState == .foregroundActive })?.keyWindow
                else { throw OAuth.refused }
                let b = Browser(window: window)
                browser = b
                let attempt = try Attempt()
                let (callback, redirect) = try await b.signIn(
                    attempt, host: store.host, client: existing,
                    hint: existing.flatMap { store.registrations[$0]?.credential?.idToken })
                browser = nil
                let (code, client) = try OAuth.receive(
                    callback, redirect: redirect, state: attempt.state, existing: existing)
                status = "Проверяем разрешения"
                let g = try await HTTP.grant([
                    "grant_type": "authorization_code", "client_id": client, "code": code,
                    "code_verifier": attempt.verifier, "redirect_uri": redirect.absoluteString,
                    "resource": OAuth.resource,
                ])
                let credential = try Credentials(g)
                let keys = try await HTTP.data(HTTP.request(OAuth.issuer + "/.well-known/jwks.json"))
                let id = try Identity.verify(
                    credential.idToken, jwks: keys, client: client, nonce: attempt.nonce)
                if let original = store.registrations[client], original.subject != id.sub {
                    throw OAuth.refused
                }
                var updated = store
                updated.registrations[client] = Registration(
                    client: client, subject: id.sub, email: id.email ?? "", credential: credential,
                    number: store.registrations[client]?.number ?? store.registrations.count + 1,
                    preferredModel: store.registrations[client]?.preferredModel)
                updated.active = client
                try SecureAccounts.write(updated)
                store = updated
                generation = UUID()
                models = []
                selected = nil
                if !allowed {
                    status = "Вход выполнен. Доступ к лимиту плана не предоставлен."
                    return
                }
                try await loadCatalog()
            } catch { status = Self.message(error) }
        }
        private func token() async throws -> String {
            guard let reg = current, let c = reg.credential, c.permitted else {
                throw Issue("Нет разрешения на использование плана. Войдите заново.")
            }
            if c.expires.timeIntervalSinceNow > 90 { return c.access }
            let before = generation
            let g = try await HTTP.grant([
                "grant_type": "refresh_token", "client_id": reg.client, "refresh_token": c.refresh,
                "resource": OAuth.resource,
            ])
            let updated = try Credentials(g, prior: c)
            guard generation == before else { throw CancellationError() }
            var next = store
            next.registrations[reg.client]?.credential = updated
            try SecureAccounts.write(next)
            store = next
            guard updated.permitted else {
                models = []
                selected = nil
                throw Issue("Разрешение на использование плана отозвано.")
            }
            return updated.access
        }
        private func loadCatalog() async throws {
            let before = generation
            models = []
            selected = nil
            status = "Загрузка списка моделей"
            let access = try await token()
            let choices = try await HTTP.catalog(access)
            guard before == generation else { throw CancellationError() }
            models = choices
            if let preferred = current?.preferredModel {
                selected = choices.first { $0.slug == preferred }?.slug
                status = selected == nil ? "Выбранная модель больше недоступна. Выберите другую." : ""
            } else {
                selected = choices.first?.slug
                status = ""
            }
            if choices.isEmpty { status = "Нет доступных моделей для этого аккаунта." }
        }
        public func refresh() async {
            guard allowed, !busy, !sending else { return }
            busy = true
            generation = UUID()
            defer { busy = false }
            do { try await loadCatalog() } catch { status = Self.message(error) }
        }
        public func logout() async {
            guard !busy, let account = current else { return }
            busy = true
            defer { busy = false }
            cancelSend()
            generation = UUID()
            models = []
            selected = nil
            var cleared = store
            cleared.active = nil
            cleared.registrations[account.client]?.credential = nil
            do {
                try SecureAccounts.write(cleared)
                store = cleared
            } catch {
                status = "Не удалось удалить сохранённый сеанс. Разблокируйте iPhone и повторите."
                return
            }
            status = "Выполняется выход"
            guard let grant = account.credential else {
                status = "Вы вышли из ChatGPT"
                return
            }
            do {
                _ = try await HTTP.data(
                    HTTP.request(
                        OAuth.issuer + "/api/accounts/oauth/revoke",
                        form: [
                            "client_id": account.client, "token": grant.refresh,
                            "token_type_hint": "refresh_token",
                        ]))
                status = "Вы вышли из ChatGPT"
            } catch {
                status =
                    "Сеанс удалён на iPhone. Отзыв не подтверждён. Проверьте подключения в настройках ChatGPT."
            }
        }
        public func cancelSend() { transfer?.cancel() }
        public func provider(
            for selection: Destination, validate: @escaping @Sendable () async throws -> Void
        ) -> any TextProvider {
            Client(service: self, destination: selection, validate: validate)
        }
        fileprivate func send(
            _ request: TextRequest, to choice: Destination,
            validate: @escaping @Sendable () async throws -> Void
        ) async throws -> Data {
            guard !busy, !sending, destination == choice, choice.model.slug == request.model else {
                throw Issue("Аккаунт или модель изменились. Подтвердите заново.")
            }
            sending = true
            defer {
                sending = false
                transfer = nil
            }
            let task = Task {
                try Task.checkCancellation()
                try await validate()
                let payload = try Wire.body(request)
                let access = try await token()
                try Task.checkCancellation()
                try await validate()
                guard destination == choice else { throw CancellationError() }
                return try await HTTP.infer(payload, token: access)
            }
            transfer = task
            let result = try await withTaskCancellationHandler(
                operation: { try await task.value }, onCancel: { task.cancel() })
            guard choice == destination else { throw CancellationError() }
            return result
        }
        public static func message(_ error: Error) -> String {
            if let issue = error as? Issue { return issue.message }
            if error is CancellationError { return "Действие отменено" }
            if error is URLError { return "Нет соединения с ChatGPT. Автоматического повтора не будет." }
            return "Не удалось проверить ответ ChatGPT. Повторите вручную."
        }
    }
    private struct Client: TextProvider {
        let service: ChatService, destination: Destination
        let validate: @Sendable () async throws -> Void
        func send(_ request: TextRequest) async throws -> Data {
            try await service.send(request, to: destination, validate: validate)
        }
    }
#endif
