import Foundation

/// A block is committed only after all of its evidence has been validated against
/// that block. A checkpoint never replaces the last published report.
public struct SummaryProgress: Codable, Sendable {
    private let recording: UUID
    private let generation: UUID
    private let revision: Int
    private let engine: String
    private let total: Int
    private var combined: Report?
    public private(set) var offset = 0

    public init(_ memo: Memo, engine: String) {
        recording = memo.id
        generation = memo.job
        revision = memo.revision
        total = memo.lines.count
        self.engine = engine
    }

    public func matches(_ memo: Memo, engine: String) -> Bool {
        recording == memo.id && generation == memo.job && revision == memo.revision
            && self.engine == engine && total == memo.lines.count && (0...total).contains(offset)
            && (offset == 0) == (combined == nil)
    }

    public mutating func commit(_ report: Report, range: Range<Int>, memo: Memo) throws {
        guard matches(memo, engine: engine), range.lowerBound == offset, !range.isEmpty,
            range.upperBound <= total
        else { throw Issue("Нарушена последовательность фрагментов") }
        let block = try report.checked(Array(memo.lines[range]))
        if combined == nil { combined = block } else { combined?.append(block) }
        offset = range.upperBound
    }

    public func finish(_ memo: Memo) throws -> Report {
        guard offset == total, matches(memo, engine: engine), let combined else {
            throw Issue("Обработаны не все реплики")
        }
        return try combined.checked(memo.lines)
    }
}
