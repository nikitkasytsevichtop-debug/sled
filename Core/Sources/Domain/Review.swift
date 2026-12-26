import Foundation

/// Immutable selection for one analysis. Only a transport receives a TextRequest.
public struct Review: Sendable {
    public let id: UUID, job: UUID, revision: Int
    public let lines: [Line], model: String
    public let batches: [[Line]]
    public init(memo: Memo, excluding: Set<String>, model: String) {
        id = memo.id
        job = memo.job
        revision = memo.revision
        self.model = model
        lines = memo.lines.filter { !excluding.contains($0.id) }
        var groups = [[Line]]()
        var size = 0
        for line in lines {
            let weight = line.text.utf8.count + 96
            if groups.isEmpty || size + weight > 16000 {
                groups.append([])
                size = 0
            }
            groups[groups.count - 1].append(line)
            size += weight
        }
        batches = groups
    }
    public func validate(_ memo: Memo) throws {
        let included = Set(lines.map(\.id))
        guard !lines.isEmpty, id == memo.id, job == memo.job, revision == memo.revision, !memo.pending,
            included.count == lines.count, memo.lines.filter({ included.contains($0.id) }) == lines
        else {
            throw Issue("Запись изменилась. Снова проверьте текст.")
        }
    }
    public func analyze(with provider: any TextProvider, progress: @Sendable (Int) async -> Void) async throws
        -> Report
    {
        var combined: Report?
        for (index, group) in batches.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1)
            let approval = Consent(revision: revision, request: TextRequest(group, model: model))
            let part = try await approval.submit(current: revision, to: provider)
            if combined == nil { combined = part } else { combined?.append(part) }
        }
        guard let combined else { throw Issue("Выберите реплики") }
        return try combined.checked(lines)
    }
}
