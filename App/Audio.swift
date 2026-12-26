import AVFoundation
import Domain
import Foundation
import Observation
import Storage
import UIKit
import os

let signs = OSSignposter(subsystem: "app.sled.recorder", category: "Audio")
var fm: FileManager { FileManager.default }
func freeSpace(_ url: URL, _ need: Int64) throws {
    let bytes =
        try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage ?? 0
    guard bytes > need + 32_000_000 else { throw Issue("Недостаточно места. Освободите память на iPhone.") }
}
func protectedFolder(_ url: URL) throws {
    var url = url
    try fm.createDirectory(
        at: url, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try url.setResourceValues(flags)
}
enum AudioFiles {
    static func inspect(_ url: URL, full: Bool = true) throws -> Part {
        let f = try AVAudioFile(forReading: url)
        let rate = f.processingFormat.sampleRate
        guard rate > 0, f.length > 0,
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)
        else { throw Issue("Не удалось прочитать аудио") }
        var peaks = [Float]()
        repeat {
            try Task.checkCancellation()
            try f.read(into: b)
            if b.frameLength == 0 { break }
            if let p = b.floatChannelData?[0] { peaks.append(peak(p, Int(b.frameLength))) }
        } while full && f.framePosition < f.length
        guard !peaks.isEmpty else { throw Issue("В файле нет звука") }
        return Part(url.lastPathComponent, Double(f.length) / rate, peaks)
    }
    static func peak(_ p: UnsafePointer<Float>, _ n: Int) -> Float {
        var v: Float = 0
        for i in 0..<n { v = max(v, abs(p[i])) }
        return min(1, sqrt(v))
    }
    static func imported(_ url: URL, vault: Vault, mode: Mode) async throws -> Memo {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ["m4a", "mp3", "wav"].contains(ext) else { throw Issue("Выберите M4A, MP3 или WAV") }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try freeSpace(vault.root, Int64(size))
        var m = Memo(mode: mode)
        m.source = "Файлы"
        m.title = url.deletingPathExtension().lastPathComponent
        let dir = vault.folder(m.id)
        let dest = dir.appendingPathComponent("0." + ext)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        do {
            try fm.copyItem(at: url, to: dest)
            try fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dest.path)
            m.parts = [try inspect(dest)]
            try await vault.save(m)
            return m
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
    static func recover(_ original: Memo, dir: URL) throws -> Memo {
        var m = original
        let files = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".caf") }.sorted()
        for name in files where !m.parts.contains(where: { $0.name == name }) {
            let url = dir.appendingPathComponent(name)
            guard var part = try? inspect(url) else {
                m.interruptions.append("Повреждён фрагмент \(name)")
                continue
            }
            if name.hasPrefix("writing-") {
                part.name = String(name.dropFirst(8))
                guard part.safe else { continue }
                try fm.moveItem(at: url, to: dir.appendingPathComponent(part.name))
            }
            if part.safe { m.parts.append(part) }
        }
        m.parts.sort { $0.name < $1.name }
        m.status = "Восстановлено после прерывания"
        m.marks = m.marks.filter { $0 <= m.duration }
        return m
    }
    @MainActor static func composition(_ m: Memo, dir: URL) async throws -> AVMutableComposition {
        let c = AVMutableComposition()
        guard
            let track = c.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Issue("Плеер недоступен") }
        for p in m.parts {
            let a = AVURLAsset(url: dir.appendingPathComponent(p.name))
            guard let t = try await a.loadTracks(withMediaType: .audio).first else {
                throw Issue("Нет дорожки")
            }
            let range = try await t.load(.timeRange)
            try track.insertTimeRange(range, of: t, at: c.duration)
        }
        return c
    }
}

// No actor hops in the real-time callback. All file state belongs to queue.
private final class DiskWriter: @unchecked Sendable {
    let ring: SampleRing
    private let queue = DispatchQueue(label: "sled.audio", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let origin: Double
    private let dir: URL, rate: Double, buffer: AVAudioPCMBuffer
    private var file: AVAudioFile?
    private var frames = 0
    private var peaks = [Float]()
    private var memo: Memo
    private var failed = false
    private var base: Double
    private var lastDrop = 0
    private let publish: @MainActor @Sendable (Double, Float, String?) -> Void
    init(
        _ m: Memo, _ directory: URL, _ hz: Double,
        _ publish: @escaping @MainActor @Sendable (Double, Float, String?) -> Void
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 1),
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)
        else { throw Issue("Не удалось настроить микрофон") }
        ring = SampleRing(capacity: Int(hz * 2))
        dir = directory
        rate = hz
        buffer = b
        memo = m
        base = m.duration
        origin = m.duration
        self.publish = publish
    }
    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        self.timer = timer
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(45))
        timer.resume()
    }
    func mark() {
        let timestamp = origin + Double(ring.accepted) / rate
        queue.async {
            self.memo.marks.append(timestamp)
            do { try self.journal() } catch { self.fail(error) }
        }
    }
    private func journal() throws {
        try JSONEncoder().encode(memo).write(to: dir.appendingPathComponent("memo.json"), options: .atomic)
    }
    private func close() throws {
        guard let current = file else { return }
        let temp = current.url
        current.close()
        file = nil
        guard frames > 0 else { return }
        let name = String(temp.lastPathComponent.dropFirst(8))
        try fm.moveItem(at: temp, to: dir.appendingPathComponent(name))
        let span = Double(frames) / rate
        memo.parts.append(Part(name, span, peaks))
        base += span
        frames = 0
        peaks = []
        try journal()
        signs.emitEvent("Segment")
    }
    private func fail(_ error: Error) {
        failed = true
        let msg = (error as? Issue)?.message ?? "Ошибка записи на диск. Проверьте свободное место."
        memo.interruptions.append(msg)
        Task { @MainActor [publish] in publish(0, 0, msg) }
    }
    private func drain() {
        guard !failed, let p = buffer.floatChannelData?[0] else { return }
        do {
            var level: Float = 0
            var changed = false
            while true {
                let n = ring.read(p, maxCount: 2048)
                if n == 0 { break }
                if file == nil {
                    try freeSpace(dir, 2_000_000)
                    let index = (memo.parts.last.flatMap { Int($0.name.prefix(8)) } ?? -1) + 1
                    let name = String(format: "writing-%08d.caf", index)
                    guard !fm.fileExists(atPath: dir.appendingPathComponent(name).path) else {
                        throw Issue("Завершите запись для восстановления фрагмента")
                    }
                    file = try AVAudioFile(
                        forWriting: dir.appendingPathComponent(name),
                        settings: [
                            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                            AVLinearPCMIsNonInterleaved: false,
                        ])
                    if memo.parts.isEmpty { signs.emitEvent("FirstBuffer") }
                }
                changed = true
                buffer.frameLength = AVAudioFrameCount(n)
                try file?.write(from: buffer)
                frames += n
                let v = AudioFiles.peak(p, n)
                peaks.append(v)
                level = max(level, v)
                if frames >= Int(rate * 5) { try close() }
            }
            let loss = ring.dropped
            if loss > lastDrop {
                memo.interruptions.append(
                    String(
                        format: "Потеряно %.2f с у %.2f с", Double(loss - lastDrop) / rate,
                        base + Double(frames) / rate))
                lastDrop = loss
                try journal()
            }
            if changed {
                let pos = base + Double(frames) / rate
                let v = level
                Task { @MainActor [publish] in publish(pos, v, nil) }
            }
        } catch { fail(error) }
    }
    func finish(reason: String) async -> Memo {
        timer?.cancel()
        timer = nil
        return await withCheckedContinuation { continuation in
            queue.async {
                self.drain()
                do { try self.close() } catch { self.fail(error) }
                if !reason.isEmpty {
                    self.memo.interruptions.append("\(Int(self.memo.duration)) с · " + reason)
                    do { try self.journal() } catch { self.fail(error) }
                }
                continuation.resume(returning: self.memo)
            }
        }
    }
}

@MainActor @Observable final class Capture {
    enum Phase { case idle, starting, live, paused, finishing }
    var phase = Phase.idle
    var seconds = 0.0
    var levels = [Float]()
    var route = ""
    var warning = ""
    var marks = 0
    private var engine: AVAudioEngine?
    private var writer: DiskWriter?
    private var sessionMemo: Memo?
    private var token = UUID()
    var active: Bool { phase != .idle }
    var recording: Bool { phase == .live }
    func begin(vault: Vault, mode: Mode) async throws {
        guard phase == .idle || phase == .paused else { return }
        let fresh = phase == .idle
        phase = .starting
        signs.emitEvent("Start")
        do {
            if fresh {
                guard await AVAudioApplication.requestRecordPermission() else {
                    throw Issue("Разрешите доступ к микрофону в настройках iOS")
                }
                seconds = 0
                marks = 0
                levels = []
                warning = ""
                var m = Memo(mode: mode)
                m.status = "Идёт запись"
                try await vault.create(m)
                sessionMemo = m
            }
            guard var m = sessionMemo else { throw Issue("Нет активной записи") }
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try s.setActive(true)
            let audio = AVAudioEngine()
            let input = audio.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
                !format.isInterleaved
            else { throw Issue("Микрофон недоступен") }
            route = s.currentRoute.inputs.first?.portName ?? "Микрофон"
            if fresh { m.source = route }
            let id = UUID()
            token = id
            let w = try DiskWriter(m, vault.folder(m.id), format.sampleRate) { [weak self] t, v, msg in
                guard let self, self.token == id, self.recording else { return }
                if let msg {
                    Task { await self.pause(msg) }
                    return
                }
                self.seconds = t
                self.levels.append((self.levels.last ?? 0) * 0.45 + v * 0.55)
                if self.levels.count > 64 { self.levels.removeFirst() }
            }
            let ring = w.ring
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(ring))
            engine = audio
            try audio.start()
            writer = w
            phase = .live
            w.start()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
            try? AVAudioSession.sharedInstance().setActive(false)
            if fresh, let m = sessionMemo {
                try? await vault.remove(m.id)
                sessionMemo = nil
            }
            phase = fresh ? .idle : .paused
            throw error
        }
    }
    private nonisolated static func tap(_ ring: SampleRing) -> AVAudioNodeTapBlock {
        { buffer, _ in
            if let p = buffer.floatChannelData?[0] { ring.write(p, count: Int(buffer.frameLength)) }
        }
    }
    func mark() {
        guard recording else { return }
        writer?.mark()
        marks += 1
    }
    func pause(_ reason: String = "") async {
        guard recording else { return }
        phase = .finishing
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        if let m = await writer?.finish(reason: reason) {
            seconds = m.duration
            sessionMemo = m
        }
        writer = nil
        warning = reason
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .paused
    }
    func stop(_ vault: Vault) async throws -> Memo? {
        if recording { await pause() }
        guard phase == .paused, var m = sessionMemo else { return nil }
        phase = .finishing
        defer {
            phase = .idle
            sessionMemo = nil
        }
        let snapshot = m
        m = try await Task.detached { try AudioFiles.recover(snapshot, dir: vault.folder(snapshot.id)) }.value
        guard !m.parts.isEmpty else { throw Issue("Нет читаемых фрагментов") }
        m.status = m.interruptions.isEmpty ? "Сохранено" : "Есть прерывания"
        try await vault.save(m)
        signs.emitEvent("Stop")
        return m
    }
}
