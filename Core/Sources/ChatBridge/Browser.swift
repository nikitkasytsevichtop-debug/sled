#if os(iOS)
    import AuthenticationServices
    import Network
    import Domain
    import UIKit

    /// Only listens on IPv4 loopback, only during a user-initiated sign-in.
    /// The code is consumed locally. No HTML or Javascript receives credentials.
    @MainActor final class Browser: NSObject, ASWebAuthenticationPresentationContextProviding {
        private var web: ASWebAuthenticationSession?
        private var listener: NWListener?
        private var expiry: Task<Void, Never>?
        private var continuation: CheckedContinuation<(URL, URL), Error>?
        private let window: UIWindow
        init(window: UIWindow) { self.window = window }
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
        func signIn(_ attempt: Attempt, host: String, client: String?, hint: String?) async throws -> (
            URL, URL
        ) {
            let config = NWParameters.tcp
            config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let socket = try NWListener(using: config)
            listener = socket
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finish(.failure(Issue("Время ожидания входа истекло.")))
                }
                socket.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.continuation != nil else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener?.port?.rawValue,
                                let redirect = URL(string: "http://127.0.0.1:\(port)" + OAuth.callback)
                            else {
                                self.cancel()
                                return
                            }
                            do {
                                let url = try attempt.url(
                                    host: host, client: client, redirect: redirect, hint: hint)
                                let web = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) {
                                    [weak self] _, _ in
                                    Task { @MainActor in self?.cancel() }
                                }
                                web.presentationContextProvider = self
                                self.web = web
                                if !web.start() { self.finish(.failure(OAuth.refused)) }
                            } catch { self.finish(.failure(error)) }
                        case .failed:
                            self.finish(
                                .failure(Issue("Не удалось открыть локальный адрес возврата ChatGPT.")))
                        default: break
                        }
                    }
                }
                socket.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, let port = self.listener?.port?.rawValue else {
                            connection.cancel()
                            return
                        }
                        connection.start(queue: .main)
                        self.read(connection, port: port, attempt: attempt, client: client, bytes: Data())
                    }
                }
                socket.start(queue: .main)
            }
        }
        private func read(
            _ connection: NWConnection, port: UInt16, attempt: Attempt, client: String?, bytes: Data
        ) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
                [weak self] data, _, done, error in
                Task { @MainActor in
                    guard let self, self.continuation != nil, let data, error == nil,
                        bytes.count + data.count <= 16384
                    else {
                        connection.cancel()
                        return
                    }
                    let all = bytes + data
                    let header = String(decoding: all, as: UTF8.self)
                    guard header.contains("\r\n\r\n") else {
                        if done {
                            connection.cancel()
                        } else {
                            self.read(connection, port: port, attempt: attempt, client: client, bytes: all)
                        }
                        return
                    }
                    let lines = header.components(separatedBy: "\r\n")
                    let request = lines[0].split(separator: " ")
                    let base = "http://127.0.0.1:\(port)"
                    guard request.count == 3, request[0] == "GET", request[1].hasPrefix(OAuth.callback + "?"),
                        lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port)" }),
                        let url = URL(string: base + String(request[1])),
                        let redirect = URL(string: base + OAuth.callback),
                        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                            $0.name == "state"
                        })?.value == attempt.state
                    else {
                        connection.cancel()
                        return
                    }
                    let reply =
                        "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nВернитесь в приложение «След»."
                    connection.send(
                        content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    self.finish(.success((url, redirect)))
                }
            }
        }
        func cancel() { finish(.failure(CancellationError())) }
        private func finish(_ result: Result<(URL, URL), Error>) {
            guard let continuation else { return }
            self.continuation = nil
            expiry?.cancel()
            expiry = nil
            listener?.cancel()
            listener = nil
            web?.cancel()
            web = nil
            continuation.resume(with: result)
        }
    }
#endif
