#if canImport(Security)
    import Foundation
    import Security
    import CryptoKit
    import Domain

    enum SecureAccounts {
        private static var query: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "app.sled.recorder.chatgpt",
                kSecAttrAccount as String: "registrations.v1",
                kSecAttrSynchronizable as String: false,
            ]
        }
        static func read() throws -> Accounts {
            var q = query
            q[kSecReturnData as String] = true
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            if status == errSecItemNotFound { return Accounts() }
            guard status == errSecSuccess, let data = item as? Data else {
                throw Issue("Не удалось открыть Связку ключей. Разблокируйте iPhone.")
            }
            return try JSONDecoder().decode(Accounts.self, from: data)
        }
        static func write(_ value: Accounts) throws {
            let fields: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(value),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(fields) { _, b in b } as CFDictionary, nil)
            }
            guard status == errSecSuccess else {
                throw Issue("Сохранение в Связку ключей не удалось. Проверьте подпись приложения.")
            }
        }
    }

    extension Data {
        init(base64url: String) throws {
            let value = base64url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
                of: "_", with: "/")
            guard
                let d = Data(
                    base64Encoded: value + String(repeating: "=", count: (4 - value.utf8.count % 4) % 4))
            else { throw OAuth.refused }
            self = d
        }
        var urlEncoded: String {
            base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
                of: "/", with: "_"
            ).replacingOccurrences(of: "=", with: "")
        }
    }
    struct Identity: Decodable {
        let sub: String, email: String?, iss: String, exp: Double, nonce: String, aud: String
        private struct Header: Decodable { let kid: String, alg: String }
        private struct Keys: Decodable {
            struct Key: Decodable {
                let kid: String, kty: String, n: String?, e: String?, alg: String?, use: String?
            }
            let keys: [Key]
        }
        // SecKey accepts an RSA public key in PKCS#1 DER representation.
        private static func der(_ tag: UInt8, _ data: Data) -> Data {
            let n = data.count
            if n < 128 { return Data([tag, UInt8(n)]) + data }
            if n < 256 { return Data([tag, 0x81, UInt8(n)]) + data }
            return Data([tag, 0x82, UInt8(n >> 8), UInt8(n & 255)]) + data
        }
        private static func integer(_ value: String) throws -> Data {
            let bytes = try Data(base64url: value)
            guard let first = bytes.first, bytes.count <= 1024 else { throw OAuth.refused }
            return der(2, first >= 128 ? Data([0]) + bytes : bytes)
        }
        static func verify(_ jwt: String, jwks: Data, client: String, nonce: String) throws -> Identity {
            let parts = jwt.components(separatedBy: ".")
            guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { throw OAuth.refused }
            let decoder = JSONDecoder()
            let header = try decoder.decode(Header.self, from: Data(base64url: parts[0]))
            let keys = try decoder.decode(Keys.self, from: jwks)
            guard header.alg == "RS256",
                let k = keys.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
                k.alg == nil || k.alg == "RS256", k.use == nil || k.use == "sig", let n = k.n, let e = k.e
            else { throw OAuth.refused }
            let pk = try der(0x30, integer(n) + integer(e))
            let attributes: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            ]
            let payload = Data((parts[0] + "." + parts[1]).utf8)
            let signature = try Data(base64url: parts[2])
            guard let key = SecKeyCreateWithData(pk as CFData, attributes as CFDictionary, nil),
                SecKeyVerifySignature(
                    key, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, signature as CFData, nil)
            else { throw OAuth.refused }
            let id = try decoder.decode(Self.self, from: Data(base64url: parts[1]))
            guard id.iss == OAuth.issuer, id.aud == client, id.exp > Date().timeIntervalSince1970,
                id.nonce == nonce, !id.sub.isEmpty
            else { throw OAuth.refused }
            return id
        }
    }
    struct Attempt: Sendable {
        let state = UUID().uuidString
        let nonce = UUID().uuidString
        let verifier: String
        init() throws {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
                throw OAuth.refused
            }
            verifier = Data(bytes).urlEncoded
        }
        func url(host: String, client: String?, redirect: URL, hint: String? = nil) throws -> URL {
            var fields = [
                "client_id": client ?? OAuth.initial, "ext_agent_host_id": host, "response_type": "code",
                "scope": OAuth.scopes, "resource": OAuth.resource, "state": state, "nonce": nonce,
                "redirect_uri": redirect.absoluteString, "code_challenge_method": "S256",
                "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).urlEncoded,
            ]
            if client == nil {
                fields["agent_name_hint"] = "След"
            } else if let hint {
                fields["id_token_hint"] = hint
            }
            guard let url = URL(string: OAuth.issuer + "/api/accounts/authorize?" + OAuth.form(fields)) else {
                throw OAuth.refused
            }
            return url
        }
    }
#endif
