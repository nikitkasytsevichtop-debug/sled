import Domain
import Foundation
import Storage
import Testing

private let line = Line("s17", 0, 1, "Не 150, а 115 рублей. Срок пока не согласовали.", 2)
private let json =
    #"{"schemaVersion":1,"title":"Замер","summary":[{"text":"115 рублей","refs":["s17"]}],"topics":[],"decisions":[],"tasks":[],"questions":[]}"#
private struct Fake: TextProvider {
    func send(_ request: TextRequest) async throws -> Data { Data(json.utf8) }
}
@Test func references() throws {
    for bad in [
        "{}", json.replacingOccurrences(of: "s17", with: "s5"),
        json.replacingOccurrences(of: "1,", with: "2,"),
        json.replacingOccurrences(of: "115", with: "<think>"),
    ] {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(Report.self, from: Data(bad.utf8)).checked([line])
        }
    }
}
@Test func oneUse() async throws {
    let c = Consent(revision: 1, request: TextRequest([line], model: "test"))
    await #expect(throws: Issue.self) { try await c.submit(current: 2, to: Fake()) }
    let result = try await c.submit(current: 1, to: Fake())
    #expect(result.summary.first?.text == "115 рублей")
    await #expect(throws: Issue.self) { try await c.submit(current: 1, to: Fake()) }
}
@Test func offline() async {
    await #expect(throws: Issue.self) { try await DisabledChatGPT().send(TextRequest([line], model: "none")) }
}
@Test func paths() {
    for name in ["../0.wav", "/0.caf", "0.caf/..", "0.wav.exe", "a.caf", "00..wav"] {
        #expect(!Part(name, 2).safe)
    }
}
@Test func persistence() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = try Vault(dir)
    var m = Memo()
    m.parts = [Part("0.wav", 1)]
    m.lines = [line]
    m.title = "Отчёт"
    m.marks = [0.5]
    try await vault.create(m)
    let stale = m
    m.invalidate()
    try await vault.save(m)
    await #expect(throws: CancellationError.self) { try await vault.save(stale, expect: stale.job) }
    try await vault.reconcile()
    let found = try await vault.page("ОТЧЕТ")
    #expect(found.first?.id == m.id)
    let hits = try await vault.page("115")
    #expect(hits.count == 1)
    let audio = Data(repeating: 1, count: 1_050_000)
    try audio.write(to: vault.folder(m.id).appendingPathComponent("0.wav"))
    let file = dir.appendingPathComponent("backup.sled")
    try Archive.pack([m], root: dir, to: file)
    let staging = dir.appendingPathComponent("stage")
    let restored = try Archive.unpack(file, into: staging)
    #expect(restored[0].marks == m.marks && restored[0].lines == m.lines && restored[0].id != m.id)
    #expect(
        try Data(contentsOf: staging.appendingPathComponent(restored[0].id.uuidString + "/0.wav")) == audio)
    try Data("SLED01".utf8).write(to: file)
    #expect(throws: Issue.self) { try Archive.unpack(file, into: dir.appendingPathComponent("invalid")) }
    try await vault.remove(m.id)
    await #expect(throws: (any Error).self) { try await vault.save(stale, expect: stale.job) }
}
@Test func wrapAndOverflow() {
    let ring = SampleRing(capacity: 5)
    ring.write([1, 2, 3, 4], count: 4)
    var buffer = [Float](repeating: 0, count: 5)
    #expect(ring.read(&buffer, maxCount: 2) == 2)
    ring.write([5, 6, 7], count: 3)
    ring.write([8, 9], count: 2)
    #expect(ring.dropped == 2)
    #expect(ring.read(&buffer, maxCount: 5) == 5)
    #expect(buffer == [3, 4, 5, 6, 7])
}
@Test func atomicReplacement() throws {
    var m = Memo()
    m.lines = [line]
    m.result = try ResultStamp(JSONDecoder().decode(Report.self, from: Data(json.utf8)), "test", 0)
    m.beginReplacement()
    #expect(throws: Issue.self) { try m.finishReplacement() }
    #expect(m.lines == [line] && m.result != nil)
    m.replacement = [Line("s1", 0, 1, "Новая реплика")]
    try m.finishReplacement()
    #expect(m.lines.first?.id == "s1" && m.result == nil)
}
@Test func launchRecovery() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = try Vault(dir)
    var m = Memo()
    try await vault.create(m)
    let empty = try await vault.page()
    #expect(empty.isEmpty)
    m.parts = [Part("0.wav", 1)]
    try await vault.save(m)
    let trash = dir.appendingPathComponent("deleted-" + m.id.uuidString)
    try FileManager.default.moveItem(at: vault.folder(m.id), to: trash)
    try await vault.prune()
    let remaining = try await vault.page()
    #expect(remaining.isEmpty && !FileManager.default.fileExists(atPath: trash.path))
}
@Test func indexUpdate() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = try Vault(dir)
    var m = Memo()
    m.parts = [Part("0.m4a", 5)]
    m.title = "Всё решили"
    m.favorite = true
    try await vault.create(m)
    let found = try await vault.page("все реш", star: true)
    #expect(found.count == 1)
    m.title = "Другая запись"
    try await vault.save(m)
    let old = try await vault.page("решили")
    #expect(old.isEmpty)
    try await vault.remove(m.id)
    let deleted = try await vault.page("другая")
    #expect(deleted.isEmpty)
}

@Test func interruptedSummary() async throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    var memo = Memo()
    memo.lines = [line, Line("s18", 1, 2, "Второй фрагмент")]
    memo.parts = [Part("0.wav", 2)]
    memo.pending = true
    let report = try JSONDecoder().decode(Report.self, from: Data(json.utf8))
    memo.result = ResultStamp(report, "Прежний результат", 0)
    let vault = try Vault(path)
    try await vault.create(memo)
    var state = try await vault.summaryProgress(memo, engine: "v1")
    try state.commit(report, range: 0..<1, memo: memo)
    try await vault.checkpoint(state, memo: memo, engine: "v1")
    let reopened = try Vault(path)
    let stored = try await reopened.load(memo.id)
    #expect(stored.result?.model == "Прежний результат")
    let reset = try await reopened.summaryProgress(stored, engine: "v2")
    #expect(reset.offset == 0)
    var resumed = try await reopened.summaryProgress(stored, engine: "v1")
    #expect(resumed.offset == 1)
    #expect(throws: Issue.self) { try resumed.finish(stored) }
    #expect(throws: Issue.self) { try resumed.commit(report, range: 0..<1, memo: stored) }
    #expect(throws: Issue.self) { try resumed.commit(report, range: 1..<2, memo: stored) }
    let next = try JSONDecoder().decode(
        Report.self, from: Data(json.replacingOccurrences(of: "s17", with: "s18").utf8))
    try resumed.commit(next, range: 1..<2, memo: stored)
    #expect(try resumed.finish(stored).summary.map(\.refs) == [["s17"], ["s18"]])
    memo.invalidate()
    try await reopened.save(memo)
    await #expect(throws: CancellationError.self) {
        try await vault.checkpoint(resumed, memo: stored, engine: "v1")
    }
    #expect(
        !FileManager.default.fileExists(
            atPath: vault.folder(memo.id).appendingPathComponent("summary.partial").path))
}
@Test func editsDuringInference() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = try Vault(dir)
    var m = Memo()
    m.pending = true
    m.parts = [Part("0.wav", 1)]
    m.lines = [line]
    var report = try JSONDecoder().decode(Report.self, from: Data(json.utf8))
    report.tasks = report.summary
    m.result = ResultStamp(report, "test", m.revision)
    try await vault.create(m)
    _ = try await vault.edit(m.id, change: .favorite)
    _ = try await vault.edit(m.id, change: .rename("План ремонта"))
    let task = report.tasks[0].key
    _ = try await vault.edit(m.id, change: .toggleTask(task))
    var worker = m
    worker.cursor = 1
    let intermediate = try await vault.commitWork(worker)
    #expect(intermediate.job == m.job && intermediate.pending)
    worker.pending = false
    let final = try await vault.commitWork(worker)
    #expect(final.favorite && final.done.contains(task) && final.title == "План ремонта")
    await #expect(throws: CancellationError.self) { try await vault.commitWork(worker) }
}

@Test func selectiveStartup() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try Vault(dir)
    var finished = Memo()
    finished.parts = [Part("0.wav", 1)]
    try await db.create(finished)
    var waiting = Memo()
    waiting.parts = finished.parts
    waiting.pending = true
    try await db.create(waiting)
    let capturing = Memo()
    try await db.create(capturing)
    var orphan = Memo()
    orphan.parts = finished.parts
    let folder = db.folder(orphan.id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try JSONEncoder().encode(orphan).write(to: folder.appendingPathComponent("memo.json"))
    let restart = try Vault(dir)
    let ids = try await restart.prune()
    #expect(Set(ids) == Set([waiting.id, capturing.id, orphan.id]))
    _ = try await restart.reindexCurrent(orphan.id)
    waiting.pending = false
    try await restart.save(waiting)
    try await restart.remove(capturing.id)
    let empty = try await restart.prune()
    #expect(empty.isEmpty)
    let page = try await restart.page()
    #expect(page.count == 3)
}

@Test func markerUsesProducerClock() {
    let ring = SampleRing(capacity: 4)
    ring.write([1, 2, 3], count: 3)
    let mark = ring.accepted
    ring.write([4, 5], count: 2)
    #expect(ring.dropped == 2 && ring.accepted == 3)
    var output = [Float](repeating: 0, count: 4)
    _ = ring.read(&output, maxCount: 4)
    ring.write([6, 7], count: 2)
    #expect(mark == 3 && ring.accepted == 5)
}
