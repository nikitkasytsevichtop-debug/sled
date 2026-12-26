import Domain
import Foundation

// Each record is length-prefixed. No file paths from the archive are resolved
// until Memo.validate has checked every segment. Never replace existing IDs.
public enum Archive {
    static let magic = Data("SLED01".utf8)
    static func writeSize(_ n: UInt64, _ f: FileHandle) throws {
        var v = n.bigEndian
        try withUnsafeBytes(of: &v) { try f.write(contentsOf: $0) }
    }
    static func readSize(_ f: FileHandle) throws -> UInt64 {
        guard let d = try f.read(upToCount: 8), d.count == 8 else { throw Issue("Архив обрывается") }
        return d.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
    static func copy(_ input: FileHandle, _ output: FileHandle, _ count: UInt64) throws {
        var left = count
        while left > 0 {
            try Task.checkCancellation()
            guard let block = try input.read(upToCount: Int(min(1_048_576, left))), !block.isEmpty else {
                throw Issue("Файл неполный")
            }
            try output.write(contentsOf: block)
            left -= UInt64(block.count)
        }
    }
    public static func pack(_ snapshots: [Memo], root: URL, to url: URL) throws {
        try magic.write(to: url, options: .withoutOverwriting)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        try out.seekToEnd()
        try writeSize(UInt64(snapshots.count), out)
        for m in snapshots {
            try m.validate()
            let data = try JSONEncoder().encode(m)
            try writeSize(UInt64(data.count), out)
            try out.write(contentsOf: data)
            for part in m.parts {
                let input = try FileHandle(
                    forReadingFrom: root.appendingPathComponent(m.id.uuidString).appendingPathComponent(
                        part.name))
                defer { try? input.close() }
                let length = try input.seekToEnd()
                try input.seek(toOffset: 0)
                try writeSize(length, out)
                try copy(input, out, length)
            }
        }
        try out.synchronize()
    }
    public static func unpack(_ url: URL, into staging: URL) throws -> [Memo] {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        let bad = Issue("Неверный формат резервной копии")
        guard try f.read(upToCount: magic.count) == magic else { throw bad }
        let n = try readSize(f)
        guard n > 0, n <= 100000 else { throw bad }
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            var list = [Memo]()
            for _ in 0..<n {
                let size = try readSize(f)
                guard size <= 64 * 1024 * 1024, let data = try f.read(upToCount: Int(size)),
                    data.count == size
                else { throw bad }
                var m = try JSONDecoder().decode(Memo.self, from: data)
                try m.validate()
                m.id = UUID()
                m.job = UUID()
                m.pending = false
                m.status = "Восстановлено"
                let dir = staging.appendingPathComponent(m.id.uuidString)
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                for part in m.parts {
                    let length = try readSize(f)
                    let dest = dir.appendingPathComponent(part.name)
                    guard length > 0, fm.createFile(atPath: dest.path, contents: nil) else { throw bad }
                    let out = try FileHandle(forWritingTo: dest)
                    defer { try? out.close() }
                    try copy(f, out, length)
                }
                try JSONEncoder().encode(m).write(
                    to: dir.appendingPathComponent("memo.json"), options: .atomic)
                list.append(m)
            }
            guard (try f.read(upToCount: 1) ?? Data()).isEmpty else { throw bad }
            return list
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}
