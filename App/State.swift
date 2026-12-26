import AVFoundation
import ActivityKit
import AppIntents
import ChatBridge
import Domain
import LocalAuthentication
import Storage
import SwiftUI

@MainActor @Observable final class Library {
    static let shared = Library()
    let capture = Capture()
    @ObservationIgnored lazy var chat = ChatService()
    var vault: Vault!
    var models: Models!
    var rows = [Row]()
    var current: Memo?
    var query = ""
    var favorites = false
    var more = false
    var error = ""
    var consent = false
    var recorder = false
    var locked = false
    var ready = false
    var wantsStart = false
    var foreground = true
    var queue = [UUID]()
    var running: UUID?
    var progress = ""
    var suspended = false
    private var activityID: String?
    var player = Player()
    var share: URL?
    var startTime = Date()
    var metrics = [Double]()
    private var booted = false
    private var serial = 0
    private var worker: Task<Void, Never>?
    var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .local }
    func boot() async {
        guard !booted else { return }
        booted = true
        do {
            locked = UserDefaults.standard.bool(forKey: "lock")
            let root: URL
            #if DEBUG && targetEnvironment(simulator)
                let demo = ProcessInfo.processInfo.arguments.contains("--sled-ui-example")
                root =
                    demo
                    ? URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    : URL.applicationSupportDirectory.appendingPathComponent("Library")
            #else
                root = URL.applicationSupportDirectory.appendingPathComponent("Library")
            #endif
            try protectedFolder(root)
            vault = try Vault(root)
            #if DEBUG && targetEnvironment(simulator)
                if demo { try await SimulatorExample.install(in: vault) }
            #endif
            models = try Models()
            for old in Activity<RecorderAttributes>.activities {
                await old.end(nil, dismissalPolicy: .immediate)
            }
            let db = vault!
            let existing = try await db.prune()
            for item
                in (try? fm.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil))
                ?? [] where item.lastPathComponent.hasPrefix("sled-")
            { try? fm.removeItem(at: item) }
            ready = true
            await reload()
            if locked { await unlock() }
            if wantsStart && !locked { await start() }
            for id in existing {
                guard var m = try? await db.load(id) else { continue }
                if m.status == "Идёт запись" {
                    let old = m
                    m = try await Task.detached { try AudioFiles.recover(old, dir: db.folder(id)) }.value
                    if m.parts.isEmpty { continue }
                    try await db.save(m)
                }
                guard let latest = try? await db.reindexCurrent(id) else { continue }
                m = latest
                if m.pending && !queue.contains(m.id) && running != m.id { queue.append(m.id) }
            }
            await reload()
            pump()
        } catch {
            self.error = error.localizedDescription
            booted = false
        }
    }
    func unlock() async {
        do {
            let context = LAContext()
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Открыть записи")
            {
                locked = false
                if wantsStart { await start() }
            }
        } catch { self.error = "Нужно подтверждение владельца iPhone" }
    }
    func reload() async {
        guard ready else { return }
        serial += 1
        let ticket = serial
        do {
            let page = try await vault.page(query, star: favorites)
            if ticket == serial {
                rows = page
                more = page.count == 60
            }
        } catch { self.error = error.localizedDescription }
    }
    func nextPage() async {
        guard more else { return }
        more = false
        let ticket = serial
        do {
            let page = try await vault.page(query, star: favorites, offset: rows.count)
            if ticket == serial {
                rows += page
                more = page.count == 60
            }
        } catch { self.error = error.localizedDescription }
    }
    func show(_ id: UUID) async {
        do { current = try await vault.load(id) } catch { self.error = error.localizedDescription }
    }
    func start() async {
        if !ready || locked {
            wantsStart = true
            return
        }
        wantsStart = false
        if capture.active {
            recorder = true
            return
        }
        guard UserDefaults.standard.bool(forKey: "consent") else {
            consent = true
            return
        }
        player.clear()
        worker?.cancel()
        models.cancel()
        startTime = Date()
        do {
            try await capture.begin(vault: vault, mode: mode)
            recorder = true
            await live()
        } catch {
            self.error = error.localizedDescription
            pump()
        }
    }
    func live() async {
        let state = RecorderAttributes.ContentState(
            start: Date().addingTimeInterval(-capture.seconds),
            paused: capture.recording ? nil : Int(capture.seconds))
        let content = ActivityContent(state: state, staleDate: nil)
        if let activityID {
            await Self.updateLive(activityID, state: state)
        } else if capture.recording {
            do {
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw Issue("Недоступно") }
                activityID = try Activity.request(
                    attributes: RecorderAttributes(), content: content, pushType: nil
                ).id
            } catch { capture.warning = "Live Activity недоступна. Управляйте записью здесь." }
        }
    }
    nonisolated static func updateLive(_ id: String, state: RecorderAttributes.ContentState?) async {
        guard let item = Activity<RecorderAttributes>.activities.first(where: { $0.id == id }) else { return }
        if let state {
            await item.update(ActivityContent(state: state, staleDate: nil))
        } else {
            await item.end(nil, dismissalPolicy: .immediate)
        }
    }
    func togglePause() async {
        if capture.recording {
            await capture.pause()
        } else if capture.phase == .paused {
            do { try await capture.begin(vault: vault, mode: mode) } catch {
                capture.warning = error.localizedDescription
            }
        }
        await live()
    }
    func stop() async {
        guard capture.recording || capture.phase == .paused else { return }
        do {
            if let m = try await capture.stop(vault) {
                recorder = false
                current = m
                await reload()
                await schedule(m.id)
            }
        } catch {
            self.error = error.localizedDescription
            recorder = false
        }
        let last = activityID
        activityID = nil
        if let last { await Self.updateLive(last, state: nil) }
        pump()
    }
    func interrupt(_ reason: String) async {
        guard capture.recording else { return }
        await capture.pause(reason)
        await live()
    }
    func imported(_ url: URL) async {
        do {
            let m = try await AudioFiles.imported(url, vault: vault, mode: mode)
            current = m
            await reload()
            await schedule(m.id)
        } catch { self.error = error.localizedDescription }
    }
    func schedule(_ id: UUID, local: Bool = false, russian: Bool = false) async {
        guard !queue.contains(id), running != id else { return }
        do {
            var m = try await vault.load(id)
            if local { m.mode = .local }
            if russian {
                guard models.has("speech") else {
                    throw Issue("Установите модель речи. Текущий текст сохранён.")
                }
                m.beginReplacement()
            }
            if !m.spoken, m.cursor == 0, m.language == nil, UserDefaults.standard.bool(forKey: "ru") {
                m.language = "ru"
            }
            let previous = m.job
            m.job = UUID()
            m.pending = true
            m.status = "В очереди"
            try await vault.save(m, expect: previous)
            if current?.id == id { current = m }
            queue.append(id)
            pump()
        } catch { self.error = error.localizedDescription }
    }
    func pump() {
        guard ready, foreground, !suspended, !capture.active, models.active == nil, running == nil,
            !queue.isEmpty
        else { return }
        let id = queue.removeFirst()
        running = id
        let db = vault!
        let catalog = models.list
        worker = Task {
            defer {
                running = nil
                worker = nil
                progress = ""
                pump()
            }
            do {
                let m = try await db.load(id)
                guard m.pending else { return }
                try Task.checkCancellation()
                try await Inference.run(m, vault: db, models: catalog) { [weak self] value in
                    await self?.receive(value)
                }
            } catch {
                if var m = try? await db.load(id), m.pending {
                    if Task.isCancelled {
                        if !queue.contains(id) { queue.insert(id, at: 0) }
                    } else {
                        m.pending = false
                        m.status = (error as? Issue)?.message ?? "Ошибка обработки. Повторите попытку."
                        if let saved = try? await db.commitWork(m) { receive(saved) }
                    }
                }
            }
            await reload()
        }
    }
    func receive(_ m: Memo) {
        progress = m.status
        if let previous = current, previous.id == m.id, previous.job == m.job {
            var value = m
            if m.pending {
                value.title = previous.title
                value.favorite = previous.favorite
                value.done = previous.done
            }
            current = value
        }
    }
    func edit(_ id: UUID, _ change: MemoChange) async {
        do {
            let m = try await vault.edit(id, change: change)
            if current?.id == id { current = m }
            await reload()
        } catch { self.error = error.localizedDescription }
    }
    func mutate(_ id: UUID, _ change: (inout Memo) -> Void) async {
        if running == id { worker?.cancel() }
        queue.removeAll { $0 == id }
        do {
            var m = try await vault.load(id)
            let prior = m.job
            m.pending = false
            m.replacement = nil
            m.job = UUID()
            if m.status.contains("Расшифровка") || m.status == "В очереди" { m.status = "Приостановлено" }
            change(&m)
            try await vault.save(m, expect: prior)
            queue.removeAll { $0 == id }
            if current?.id == id { current = m }
            await reload()
        } catch { self.error = error.localizedDescription }
    }
    func delete(_ id: UUID) async {
        if running == id { worker?.cancel() }
        queue.removeAll { $0 == id }
        if current?.id == id {
            player.clear()
            current = nil
        }
        do {
            try await vault.remove(id)
            await reload()
        } catch { self.error = error.localizedDescription }
    }
}
struct StartRecording: AppIntent {
    static let title: LocalizedStringResource = "Начать запись в Следе"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        await Library.shared.start()
        return .result()
    }
}
struct StopRecording: AppIntent {
    static let title: LocalizedStringResource = "Завершить запись в Следе"
    static var openAppWhenRun: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        await Library.shared.stop()
        return .result()
    }
}
struct Shortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecording(), phrases: ["Начать запись в \(.applicationName)"],
            shortTitle: "Начать запись", systemImageName: "mic")
        AppShortcut(
            intent: StopRecording(), phrases: ["Завершить запись в \(.applicationName)"],
            shortTitle: "Завершить запись", systemImageName: "stop")
    }
}
@MainActor @Observable final class Player {
    private var audio: AVPlayer?
    var position = 0.0
    var playing = false
    var ready = false
    func prepare(_ m: Memo, dir: URL) async throws {
        clear()
        let asset = try await AudioFiles.composition(m, dir: dir)
        try Task.checkCancellation()
        audio = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        ready = true
        while !Task.isCancelled {
            if let audio {
                let t = audio.currentTime().seconds
                if t.isFinite { position = t }
                playing = audio.rate > 0
            }
            try await Task.sleep(for: .milliseconds(120))
        }
    }
    func seek(_ t: Double) {
        guard let audio else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        audio.seek(
            to: CMTime(seconds: max(0, t), preferredTimescale: 48000), toleranceBefore: .zero,
            toleranceAfter: .zero)
        audio.play()
    }
    func toggle(_ duration: Double) {
        if playing { audio?.pause() } else { seek(position >= duration - 0.1 ? 0 : position) }
    }
    func clear() {
        audio?.pause()
        audio = nil
        ready = false
        position = 0
        playing = false
    }
}
extension Library {
    func hold() {
        suspended = true
        worker?.cancel()
    }
    func resumeWork() {
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            hold()
        } else {
            suspended = false
            pump()
        }
    }
}
