import Domain
import Foundation
@preconcurrency import SpeakerKit
import Storage
@preconcurrency import WhisperKit

enum Inference {
    static func whisper(_ folder: URL) async throws -> WhisperKit {
        try await WhisperKit(
            WhisperKitConfig(
                modelFolder: folder.path, tokenizerFolder: folder, verbose: false, prewarm: false, load: true,
                download: false))
    }
    static func speaker(_ folder: URL) async throws -> SpeakerKit {
        try await SpeakerKit(
            PyannoteConfig(
                modelFolder: folder.path, download: false, load: true, verbose: false,
                concurrentSegmenterWorkers: 1, concurrentEmbedderWorkers: 1))
    }
    static func probe(_ id: String, _ folder: URL) async throws {
        switch id {
        case "speech":
            let w = try await whisper(folder)
            await w.unloadModels()
        case "voices":
            let s = try await speaker(folder)
            await s.unloadModels()
        case "notes": _ = try Qwen(folder)
        default: throw Issue("Неизвестный пакет")
        }
    }
    static func samples(_ m: Memo, _ dir: URL, _ start: Double, _ end: Double) throws -> [Float] {
        var pos = 0.0
        var a = [Float]()
        for p in m.parts {
            let next = pos + p.seconds
            if pos >= end { break }
            if next > start {
                try Task.checkCancellation()
                a += try AudioProcessor.loadAudioAsFloatArray(
                    fromPath: dir.appendingPathComponent(p.name).path, startTime: max(0, start - pos),
                    endTime: min(p.seconds, end - pos))
            }
            pos = next
        }
        return a
    }
    static func speech(_ input: Memo, _ vault: Vault, _ folder: URL, _ notify: @Sendable (Memo) async -> Void)
        async throws -> Memo
    {
        var m = input
        let w = try await whisper(folder)
        let duration = m.duration
        while m.cursor < duration {
            try Task.checkCancellation()
            let start = m.cursor
            var end = min(duration, start + 29)
            var audio = try samples(m, vault.folder(m.id), start, end)
            if end < duration, audio.count > 400000 {
                let candidate = stride(from: 384000, to: audio.count - 1600, by: 1600).min {
                    energy(audio, $0) < energy(audio, $1)
                }
                if let candidate, energy(audio, candidate) < 0.00005 {
                    audio = Array(audio.prefix(candidate + 800))
                    end = start + Double(audio.count) / 16000
                }
            }
            if audio.contains(where: { abs($0) > 0.008 }) {
                let options = DecodingOptions(
                    language: m.language, detectLanguage: m.language == nil, skipSpecialTokens: true,
                    concurrentWorkerCount: 1)
                let results = try await w.transcribe(audioArray: audio, decodeOptions: options)
                for r in results {
                    for s in r.segments where s.noSpeechProb < 0.7 {
                        let a = min(end, max(start, start + Double(s.start)))
                        let b = min(end, start + Double(s.end))
                        let text = s.text.trimmed
                        guard b > a, !text.isEmpty else { continue }
                        if let prev = (m.replacement ?? m.lines).last, prev.text == text, prev.end > a - 0.1,
                            prev.end <= start, text.count > 15
                        {
                            continue
                        }
                        let index = (m.replacement ?? m.lines).count + 1
                        let line = Line("s\(index)", a, b, text)
                        if m.replacement != nil { m.replacement?.append(line) } else { m.lines.append(line) }
                    }
                }
            }
            m.cursor = end
            m.status = "Расшифровка · \(Int(100*end/duration)) %"
            try Task.checkCancellation()
            m = try await vault.commitWork(m)
            await notify(m)
        }
        await w.unloadModels()
        try m.finishReplacement()
        m.spoken = true
        m.revision += 1
        m.status = "Текст готов"
        m = try await vault.commitWork(m)
        return m
    }
    static func energy(_ a: [Float], _ i: Int) -> Float {
        a[i..<(i + 1600)].reduce(Float.zero) { $0 + $1 * $1 } / 1600
    }
    private static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        var dot: Float = 0
        var x: Float = 0
        var y: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            x += a[i] * a[i]
            y += b[i] * b[i]
        }
        return dot / max(1e-8, sqrt(x * y))
    }
    static func diarize(_ original: Memo, _ vault: Vault, _ folder: URL) async throws -> Memo {
        var m = original
        var known = [[Float]]()
        let engine = try await speaker(folder)
        for start in stride(from: 0.0, to: m.duration, by: 120.0) {
            try Task.checkCancellation()
            let a = try samples(m, vault.folder(m.id), start, min(start + 120, m.duration))
            guard a.contains(where: { abs($0) > 0.008 }) else { continue }
            let result = try await engine.diarize(audioArray: a)
            var ids = [Int: Int]()
            for key in result.speakerCentroidEmbeddings.keys.sorted() {
                guard let vector = result.speakerCentroidEmbeddings[key] else { continue }
                let scores = known.map { similarity($0, vector) }
                if let best = scores.max(), best > 0.72, let index = scores.firstIndex(of: best),
                    !ids.values.contains(index + 1)
                {
                    ids[key] = index + 1
                } else {
                    known.append(vector)
                    ids[key] = known.count
                }
            }
            for i in m.lines.indices where m.lines[i].start >= start && m.lines[i].start < start + 120 {
                let l = m.lines[i]
                var overlap = [Int: Double]()
                for s in result.segments {
                    guard let speaker = s.speaker.speakerId, let id = ids[speaker] else { continue }
                    overlap[id, default: 0] += max(
                        0, min(l.end, start + Double(s.endTime)) - max(l.start, start + Double(s.startTime)))
                }
                if let best = overlap.max(by: { $0.value < $1.value }), best.value > (l.end - l.start) * 0.55
                {
                    m.lines[i].speaker = best.key
                }
            }
        }
        await engine.unloadModels()
        m.voices = true
        m.revision += 1
        return m
    }
    static func summarize(_ memo: Memo, model: Model, vault: Vault, notify: @Sendable (Memo) async -> Void)
        async throws -> Report
    {
        let key = "prompt1/" + model.engine + "/" + model.version
        var state = try await vault.summaryProgress(memo, engine: key)
        if state.offset == memo.lines.count { return try state.finish(memo) }
        try Task.checkCancellation()
        let session = try Qwen(model.destination)
        while state.offset < memo.lines.count {
            var progress = memo
            progress.status =
                "Подготовка итогов · " + String(state.offset) + " из " + String(memo.lines.count)
            await notify(progress)
            let (block, range) = try session.block(memo.lines, startingAt: state.offset)
            try state.commit(block, range: range, memo: memo)
            try await vault.checkpoint(state, memo: memo, engine: key)
        }
        return try state.finish(memo)
    }

    static func run(_ input: Memo, vault: Vault, models: [Model], notify: @Sendable (Memo) async -> Void)
        async throws
    {
        var m = input
        func find(_ id: String) -> Model? { models.first { $0.id == id && $0.installed } }
        if m.replacement != nil && find("speech") == nil { throw Issue("Нужна модель речи") }
        if !m.spoken || m.replacement != nil, let p = find("speech") {
            m.engine = p.engine + "-" + p.version
            m = try await speech(m, vault, p.destination, notify)
        }
        try Task.checkCancellation()
        if !m.lines.isEmpty, !m.voices, let p = find("voices") {
            m.status = "Разделение голосов"
            await notify(m)
            do {
                m = try await diarize(m, vault, p.destination)
                m = try await vault.commitWork(m)
            } catch {
                try Task.checkCancellation()
                m.interruptions.append("Не удалось разделить голоса")
            }
        }
        try Task.checkCancellation()
        if !m.spoken {
            m.status = "Нужна модель речи"
        } else if m.lines.isEmpty {
            m.status = "Речь не найдена"
        } else if m.mode == .hybrid {
            m.status = "Текст готов · подтвердите отправку в ChatGPT"
        } else if let model = find("notes") {
            m.status = "Подготовка итогов"
            await notify(m)
            let report = try await summarize(m, model: model, vault: vault, notify: notify)
            m.result = ResultStamp(report, model.label + " · " + model.engine, m.revision)

            m.status = "Итоги готовы"
        } else {
            m.status = "Текст готов · нужна модель итогов"
        }
        m.pending = false
        try Task.checkCancellation()
        m = try await vault.commitWork(m)
        await notify(m)
    }
}
