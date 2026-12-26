import CryptoKit
import Domain
import Foundation
import Observation

struct PackageFile: Decodable, Sendable {
    let path: String, url: URL, bytes: Int64, sha256: String
    func verify(_ u: URL) throws {
        let f = try FileHandle(forReadingFrom: u)
        defer { try? f.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let d = try f.read(upToCount: 1_048_576), !d.isEmpty {
            try Task.checkCancellation()
            hash.update(data: d)
            count += Int64(d.count)
        }
        guard count == bytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw Issue("Контрольная сумма не совпала. Повторите загрузку.")
        }
    }
}
struct Model: Identifiable, Decodable, Sendable {
    let id: String, label: String, engine: String, version: String, files: [PackageFile]
    var size: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var purpose: String {
        id == "speech" ? "Расшифровка" : id == "voices" ? "Разделение голосов" : "Локальные итоги"
    }
    var destination: URL { Models.root.appendingPathComponent(id) }
    var installed: Bool {
        (try? String(contentsOf: destination.appendingPathComponent(".version"), encoding: .utf8)) == version
    }
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
private struct Catalog: Decodable { let schema: Int, models: [Model] }

private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let update: @Sendable (Int64) -> Void
    let output: URL, resume: URL
    let complete: CheckedContinuation<Void, Error>
    init(_ url: URL, _ cont: CheckedContinuation<Void, Error>, _ update: @escaping @Sendable (Int64) -> Void)
    {
        output = url
        resume = url.appendingPathExtension("resume")
        complete = cont
        self.update = update
    }
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) { update(totalBytesWritten) }
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        defer { session.finishTasksAndInvalidate() }
        guard let r = downloadTask.response as? HTTPURLResponse, (200...299).contains(r.statusCode),
            r.url?.scheme == "https"
        else {
            complete.resume(throwing: Issue("Сервер не предоставил файл"))
            return
        }
        do {
            try fm.moveItem(at: location, to: output)
            complete.resume()
        } catch { complete.resume(throwing: error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        session.finishTasksAndInvalidate()
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: resume, options: .atomic)
        }
        complete.resume(throwing: error)
    }
}
@MainActor @Observable final class Models {
    nonisolated static let root = URL.applicationSupportDirectory.appendingPathComponent("Packages")
    let list: [Model]
    var active: String?
    var progress: Int64 = 0
    var speed: Int64 = 0
    var message = ""
    var paused = false
    var generation = 0
    private var work: Task<Void, Never>?
    private var transfer: URLSessionDownloadTask?
    private var baseline: Int64 = 0
    private var last = Date()
    init() throws {
        try protectedFolder(Self.root)
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json") else {
            throw Issue("Нет каталога")
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        guard catalog.schema == 1 else { throw Issue("Версия каталога не поддерживается") }
        list = catalog.models
    }
    func has(_ id: String) -> Bool {
        _ = generation
        return list.first { $0.id == id }?.installed == true
    }
    func pause() {
        guard let transfer else { return }
        paused.toggle()
        if paused { transfer.suspend() } else { transfer.resume() }
    }
    func cancel() {
        work?.cancel()
        transfer?.cancel(byProducingResumeData: { _ in })
    }
    func remove(_ model: Model) {
        guard active == nil else { return }
        do {
            try fm.removeItem(at: model.destination)
            generation += 1
        } catch { message = error.localizedDescription }
    }
    func install(_ models: [Model], wifi: Bool, source: URL? = nil) {
        guard active == nil, let first = models.first else { return }
        active = first.id
        work = Task {
            let scoped = source?.startAccessingSecurityScopedResource() ?? false
            defer {
                if scoped { source?.stopAccessingSecurityScopedResource() }
                active = nil
                work = nil
                transfer = nil
                paused = false
            }
            do {
                for m in models {
                    try Task.checkCancellation()
                    active = m.id
                    progress = 0
                    speed = 0
                    baseline = 0
                    last = Date()
                    message = "Подготовка"
                    try freeSpace(Self.root, m.size)
                    let stage = Self.root.appendingPathComponent("stage-" + m.id)
                    try protectedFolder(stage)
                    if let source { try await Task.detached { try Self.checkFolder(source, m) }.value }
                    var total: Int64 = 0
                    for f in m.files {
                        try Task.checkCancellation()
                        let out = stage.appendingPathComponent(f.path)
                        try fm.createDirectory(
                            at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if fm.fileExists(atPath: out.path) {
                            do {
                                try await Task.detached { try f.verify(out) }.value
                                total += f.bytes
                                progress = total
                                continue
                            } catch { try fm.removeItem(at: out) }
                        }
                        if let source {
                            try await Task.detached {
                                try fm.copyItem(at: source.appendingPathComponent(f.path), to: out)
                            }.value
                        } else {
                            message = "Загрузка"
                            try await download(f, out, wifi, total)
                        }
                        message = "Проверка SHA-256"
                        do { try await Task.detached { try f.verify(out) }.value } catch {
                            try? fm.removeItem(at: out)
                            throw error
                        }
                        total += f.bytes
                        progress = total
                    }
                    try Task.checkCancellation()
                    message = "Проверка запуска"
                    try await Inference.probe(m.id, stage)
                    try Task.checkCancellation()
                    try m.version.write(
                        to: stage.appendingPathComponent(".version"), atomically: true, encoding: .utf8)
                    if fm.fileExists(atPath: m.destination.path) {
                        _ = try fm.replaceItemAt(m.destination, withItemAt: stage)
                    } else {
                        try fm.moveItem(at: stage, to: m.destination)
                    }
                    generation += 1
                }
                message = "Установлено"
            } catch {
                message =
                    Task.isCancelled
                    ? "Отменено. Проверенные файлы сохранены для продолжения." : error.localizedDescription
            }
        }
    }
    private nonisolated static func checkFolder(_ root: URL, _ m: Model) throws {
        let bad = Issue("Содержимое папки не соответствует каталогу")
        var expected = Set(m.files.map(\.path))
        guard
            let e = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
        else { throw bad }
        for case let file as URL in e {
            let flags = try file.resourceValues(forKeys: [
                .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
            ])
            guard flags.isSymbolicLink != true else { throw bad }
            let path = String(file.path.dropFirst(root.path.count)).trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
            if flags.isDirectory == true {
                guard m.files.contains(where: { $0.path.hasPrefix(path + "/") }) else { throw bad }
                continue
            }
            guard flags.isRegularFile == true, expected.remove(path) != nil else { throw bad }
        }
        guard expected.isEmpty else { throw bad }
    }
    private func download(_ f: PackageFile, _ out: URL, _ wifi: Bool, _ base: Int64) async throws {
        defer { transfer = nil }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let delegate = Transfer(out, c) { [weak self] value in
                Task { @MainActor in
                    guard let self, self.active != nil else { return }
                    self.progress = base + value
                    let dt = Date().timeIntervalSince(self.last)
                    if dt > 0.6 {
                        self.speed = max(0, Int64(Double(self.progress - self.baseline) / dt))
                        self.baseline = self.progress
                        self.last = Date()
                    }
                }
            }
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = !wifi
            config.waitsForConnectivity = true
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            if let data = try? Data(contentsOf: delegate.resume) {
                transfer = session.downloadTask(withResumeData: data)
                try? fm.removeItem(at: delegate.resume)
            } else {
                transfer = session.downloadTask(with: f.url)
            }
            transfer?.resume()
        }
    }
}
