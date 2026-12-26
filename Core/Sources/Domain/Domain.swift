import Foundation

public struct Issue: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
public enum Mode: String, Codable, CaseIterable, Sendable {
    case local = "На iPhone"
    case hybrid = "Гибридный"
}
public struct Part: Codable, Sendable, Equatable {
    public var name: String, seconds: Double, peaks: [Float]
    public init(_ name: String, _ seconds: Double, _ peaks: [Float] = []) {
        self.name = name
        self.seconds = seconds
        self.peaks = peaks
    }
    public var safe: Bool {
        let a = name.split(separator: ".", omittingEmptySubsequences: false)
        return a.count == 2 && (1...9).contains(a[0].count) && a[0].allSatisfy { $0.isASCII && $0.isNumber }
            && ["caf", "mp3", "m4a", "wav"].contains(String(a[1])) && seconds.isFinite && seconds > 0
    }
}
public struct Line: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var start: Double, end: Double, text: String, speaker: Int?
    public init(_ id: String, _ start: Double, _ end: Double, _ text: String, _ speaker: Int? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
    public var alias: String { speaker.map { "Собеседник \($0)" } ?? "Речь" }
}
public struct Point: Codable, Sendable, Equatable {
    public let text: String, refs: [String]
    public var owner: String?, dueText: String?
    public var key: String { refs.sorted().joined(separator: ",") + "|" + text.normalized }
}
public struct Topic: Codable, Identifiable, Sendable {
    public var id: String, title: String, text: String, refs: [String], related: [String]
}
public struct Report: Codable, Sendable {
    public let schemaVersion: Int
    public var title: String, summary: [Point], topics: [Topic], decisions: [Point], tasks: [Point],
        questions: [Point]
    public var points: [Point] { summary + decisions + tasks + questions }
    public func checked(_ lines: [Line]) throws -> Self {
        let ids = Set(lines.map(\.id))
        let invalid = Issue("Не удалось подтвердить выводы по тексту. Повторите анализ.")
        func valid(_ text: String, _ refs: [String]) -> Bool {
            !text.trimmed.isEmpty && !text.lowercased().contains("<think") && !refs.isEmpty
                && Set(refs).isSubset(of: ids)
        }
        let safeValues =
            [title] + points.flatMap { [$0.text, $0.owner ?? "", $0.dueText ?? ""] }
            + topics.flatMap { [$0.title, $0.text] }
        guard
            !safeValues.contains(where: {
                $0.lowercased().contains("<think") || $0.lowercased().contains("</think")
            }), schemaVersion == 1, !title.trimmed.isEmpty, !title.contains("<think"),
            points.allSatisfy({ valid($0.text, $0.refs) })
        else { throw invalid }
        var seen = Set<String>()
        for t in topics {
            guard valid(t.text, t.refs), !t.title.trimmed.isEmpty, !t.id.isEmpty,
                Set(t.related).isSubset(of: seen), seen.insert(t.id).inserted
            else { throw invalid }
        }
        return self
    }
    public mutating func append(_ next: Self) {
        let prefix = "b\(topics.count)_"
        topics += next.topics.map { t in
            var x = t
            x.id = prefix + t.id
            x.related = t.related.map { prefix + $0 }
            return x
        }
        summary += next.summary
        decisions += next.decisions
        questions += next.questions
        for t in next.tasks where !tasks.contains(where: { $0.key == t.key }) { tasks.append(t) }
    }
}
public struct ResultStamp: Codable, Sendable {
    public let report: Report, model: String, revision: Int, mode: Mode, date: Date
    public init(_ report: Report, _ model: String, _ revision: Int, mode: Mode = .local) {
        self.report = report
        self.model = model
        self.mode = mode
        self.revision = revision
        date = Date()
    }
}
public struct Memo: Codable, Identifiable, Sendable {
    public var id = UUID(), date = Date(), title = "Новая запись", source = "Микрофон", favorite = false
    public var mode: Mode, parts = [Part](), marks = [Double](), interruptions = [String]()
    public var revision = 0, lines = [Line](), names = [Int: String](), done = Set<String>()
    public var result: ResultStamp?, status = "Сохранено", cursor = 0.0, spoken = false, voices = false
    public var replacement: [Line]?
    public mutating func beginReplacement() {
        replacement = []
        cursor = 0
        language = "ru"
    }
    public mutating func finishReplacement() throws {
        guard let draft = replacement else { return }
        guard !draft.isEmpty else { throw Issue("Новая расшифровка пуста. Сохранён предыдущий текст.") }
        lines = draft
        replacement = nil
        voices = false
        names = [:]
        result = nil
    }
    public var pending = false, language: String?, job = UUID(), engine = ""
    public init(mode: Mode = .local) { self.mode = mode }
    public var duration: Double { parts.reduce(0) { $0 + $1.seconds } }
    public var searchable: String {
        var words = [title] + lines.map(\.text) + Array(names.values)
        if let r = result?.report {
            words += [r.title] + r.points.map(\.text) + r.topics.map { $0.title + " " + $0.text }
        }
        return words.joined(separator: " ").normalized
    }
    public func time(_ refs: [String]) -> Double? { lines.first { $0.id == refs.first }?.start }
    public mutating func invalidate() {
        revision += 1
        job = UUID()
        pending = false
        status = "Текст изменён"
    }
    public func validate() throws {
        guard !parts.isEmpty, parts.allSatisfy(\.safe), Set(parts.map(\.name)).count == parts.count,
            marks.allSatisfy({ $0 >= 0 && $0 <= duration + 0.1 }), Set(lines.map(\.id)).count == lines.count,
            lines.allSatisfy({ $0.start >= 0 && $0.end >= $0.start && $0.end <= duration + 0.1 }),
            revision >= 0, revision < 1_000_000, cursor >= 0, cursor <= duration + 0.1
        else { throw Issue("Повреждён архив") }
        if let result { _ = try result.report.checked(lines) }
    }
}
extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    public var normalized: String { lowercased().replacingOccurrences(of: "ё", with: "е").trimmed }
}
public struct TextRequest: Sendable, Encodable {
    public let lines: [Line], model: String
    public init(_ lines: [Line], model: String) {
        self.lines = lines
        self.model = model
    }
}
public protocol TextProvider: Sendable { func send(_ request: TextRequest) async throws -> Data }
public struct DisabledChatGPT: TextProvider {
    public init() {}
    public static let reason =
        "ChatGPT недоступен. Подключите аккаунт с разрешением на использование плана. Текст остаётся на iPhone."
    public func send(_ request: TextRequest) async throws -> Data { throw Issue(Self.reason) }
}
public actor Consent {
    let revision: Int, request: TextRequest
    private var used = false
    public init(revision: Int, request: TextRequest) {
        self.revision = revision
        self.request = request
    }
    public func submit(current: Int, to provider: any TextProvider) async throws -> Report {
        guard !used, current == revision, !request.lines.isEmpty else {
            throw Issue("Нужно новое подтверждение")
        }
        used = true
        try Task.checkCancellation()
        let data = try await provider.send(request)
        try Task.checkCancellation()
        return try JSONDecoder().decode(Report.self, from: data).checked(request.lines)
    }
}
