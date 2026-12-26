import Domain
import Foundation
import Storage
import Testing

// Explicit opt-in; the data is generated in a new private temporary directory.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SLED_LOAD_TEST"] == "1"))
func archiveSearchLoad() async throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let vault = try Vault(path)
    for i in 0..<10000 {
        var m = Memo()
        m.title = "Разговор номер \(i)"
        m.parts = [Part("0.wav", 60)]
        for n in 0..<10 {
            let topic = n == 4 && i % 100 == 0 ? "Перенос замера" : "Обсуждение"
            m.lines.append(
                Line(
                    "s\(n)", Double(n * 6), Double(n * 6 + 5),
                    "\(topic) встречи, вариант \(i). Ещё один вопрос."))
        }
        try await vault.create(m)
    }
    let clock = ContinuousClock()
    for (query, expected) in [
        ("", 60), ("перенос зам", 60), ("встречи", 60), ("еще один", 60), ("отсутствует", 0),
    ] {
        var measurements = [Double]()
        for _ in 0..<100 {
            let start = clock.now
            let rows = try await vault.page(query)
            let duration = start.duration(to: clock.now).components
            measurements.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            #expect(rows.count == expected)
        }
        measurements.sort()
        print(
            "10 000 записей, 100 000 реплик, запрос [\(query)], 100 повторов, p50 \(measurements[49]) мс, p95 \(measurements[94]) мс"
        )
    }
    let page2 = try await vault.page("перенос зам", offset: 60)
    #expect(page2.count == 40)
}
