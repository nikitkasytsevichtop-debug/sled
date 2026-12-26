import Domain
import Foundation
import Storage
import Testing

@testable import ChatBridge

@Test func boundCallback() throws {
    let uri = URL(string: "http://127.0.0.1:51312/auth/callback")!
    let url = uri.absoluteString + "?state=hello&code=abc"
    func parse(_ s: String, _ old: String? = nil) throws -> String {
        try OAuth.receive(URL(string: s)!, redirect: uri, state: "hello", existing: old).client
    }
    let valid = url + "&client_id=client"
    #expect(try parse(valid) == "client")
    #expect(try parse(url, "old") == "old")
    #expect(throws: Domain.Issue.self) { try parse(valid, "old") }
    for bad in [
        url, url + "&client_id=dynamic_agent_client", valid + "&state=hello", valid + "&error=access_denied",
        valid + "&iss=other", valid + "#fragment",
        valid.replacingOccurrences(of: "51312", with: "80"),
        valid.replacingOccurrences(of: "127.0.0.1", with: "localhost"),
        valid.replacingOccurrences(of: "hello", with: "wrong"),
    ] {
        #expect(throws: Domain.Issue.self) { try parse(bad) }
    }
    #expect(OAuth.form(["field": "a +&=b"]) == "field=a%20%2B%26%3Db")
}
@Test func scopedGrant() throws {
    func credential(_ scope: String?) throws -> Credentials {
        try Credentials(
            Grant(
                access_token: "test", refresh_token: "temporary", expires_in: 3600, id_token: "test",
                scope: scope, token_type: "Bearer"))
    }
    #expect(try !credential(nil).permitted)
    #expect(try !credential("openid profile email").permitted)
    #expect(try credential(OAuth.scopes).permitted)
    let catalog = Data(
        #"{"models":[{"slug":"hidden","display_name":"A","visibility":"hide"},{"slug":"b","display_name":"B","visibility":"list"},{"slug":"b","display_name":"B","visibility":"list"}]}"#
            .utf8)
    #expect(try Choice.catalog(catalog).map(\.id) == ["b"])
}
@Test func onlyReviewedText() throws {
    var m = Memo()
    m.names = [2: "Иван"]
    m.lines = [Line("s1", 0.234, 0.567, "доступно", 2), Line("s2", 1, 2, "секрет")]
    let draft = Review(memo: m, excluding: ["s2"], model: "example")
    let body = try Wire.body(TextRequest(draft.lines, model: draft.model))
    let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(Set(obj.keys) == ["instructions", "input", "model", "store", "stream"])
    #expect(obj["store"] as? Bool == false && obj["stream"] as? Bool == true)
    let messages = try #require(obj["input"] as? [[String: String]])
    let content = try #require(messages.first?["content"])
    let sent = try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [[String: String]]
    #expect(sent == [["id": "s1", "speaker": "Собеседник 2", "text": "доступно"]])
}
@Test func completeStreamOnly() throws {
    var stream = ResponseStream()
    let done = #"data: {"type":"response.completed","response":{"status":"completed"}}"#
    #expect(try !stream.receive(#"data: {"type":"response.output_text.delta","delta":"{}"}"#))
    #expect(throws: Domain.Issue.self) { try stream.finish() }
    #expect(try stream.receive(done))
    #expect(try stream.finish() == Data("{}".utf8))
    for line in [
        "data: [DONE]", #"data: {"type":"response.failed"}"#, #"data: {"type":"response.incomplete"}"#,
    ] {
        var failed = ResponseStream()
        #expect(throws: Domain.Issue.self) { try failed.receive(line) }
    }
    for code in [401, 403, 413, 429, 500] { #expect(throws: Domain.Issue.self) { try Wire.check(code) } }
}
private struct TestClient: TextProvider {
    func send(_ request: TextRequest) async throws -> Data {
        let id = try #require(request.lines.first?.id)
        return Data(
            """
            {"schemaVersion":1,"title":"Test","summary":[{"text":"a","refs":["\(id)"]}],"topics":[],"decisions":[],"tasks":[],"questions":[]}
            """.utf8)
    }
}
@Test func hybridCommit() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = try Vault(dir)
    var m = Memo()
    m.parts = [Part("0.wav", 2)]
    m.lines = [Line("s1", 0, 1, String(repeating: "я", count: 8000)), Line("s2", 1, 2, "текст")]
    let review = Review(memo: m, excluding: [], model: "x")
    try await vault.create(m)
    let report = try await review.analyze(with: TestClient()) { _ in }
    #expect(report.summary.flatMap(\.refs) == ["s1", "s2"])
    m.favorite = true
    try await vault.save(m)
    var saved = try await vault.commitHybrid(report, review: review)
    #expect(saved.favorite && saved.result?.mode == .hybrid)
    await #expect(throws: Domain.Issue.self) { try await vault.commitHybrid(report, review: review) }
    let next = Review(memo: saved, excluding: [], model: "y")
    saved.invalidate()
    try await vault.save(saved)
    await #expect(throws: Domain.Issue.self) { try await vault.validateReview(next) }
    await #expect(throws: Domain.Issue.self) { try await vault.commitHybrid(report, review: next) }
    #expect(try await vault.load(saved.id).result?.model == "x")
}
@Test func untrustedBackupIDs() throws {
    let request = TextRequest([Line("/private/path", 0, 1, "текст")], model: "example")
    #expect(throws: Domain.Issue.self) { try Wire.body(request) }
}
#if canImport(Security)
    @Test func authorizationRequest() throws {
        let attempt = try Attempt()
        let redirect = URL(string: "http://127.0.0.1:51312/auth/callback")!
        func fields(_ client: String?) throws -> [String: String] {
            let url = try attempt.url(
                host: "urn:uuid:" + UUID().uuidString, client: client, redirect: redirect, hint: "example")
            #expect(url.host == "auth.openai.com")
            #expect(!url.absoluteString.contains(attempt.verifier))
            let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        let first = try fields(nil)
        #expect(first["client_id"] == OAuth.initial)
        #expect(first["redirect_uri"] == redirect.absoluteString)
        #expect(first["code_challenge_method"] == "S256")
        #expect(first["agent_name_hint"] == "След")
        #expect(first["id_token_hint"] == nil)
        let second = try fields("issued")
        #expect(second["client_id"] == "issued")
        #expect(second["agent_name_hint"] == nil)
        #expect(second["id_token_hint"] == "example")
    }
#endif
