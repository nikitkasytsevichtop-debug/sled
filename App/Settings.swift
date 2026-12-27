import AVFoundation
import Domain
import LocalAuthentication
import Storage
import SwiftUI
import UniformTypeIdentifiers

struct Settings: View {
    @Environment(Library.self) var lib
    @Binding var settings: Bool
    @AppStorage("mode") var mode = Mode.local.rawValue
    @AppStorage("ru") var ru = false
    @AppStorage("lock") var lock = false
    @AppStorage("wifi") var wifi = true
    @AppStorage("diagnostics") var diagnostics = false
    @State private var models = false
    @State private var export = false
    @State private var restore = false
    @State private var chooseFolder = false
    @State private var model: Model?
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                if models || lib.current != nil {
                    IconButton("back", "Назад") { if models { models = false } else { settings = false } }
                }
                Spacer()
                SledIcon(models ? "models" : "privacy")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(models ? "Модели" : "Обработка").font(.lora(35)).padding(.vertical, 12)
                    if models { packages } else { preferences }
                }.padding(.bottom, 24)
            }
            if models {
                let selected = recommended
                if !selected.isEmpty {
                    Text("Осталось скачать · " + bytes(selected.reduce(Int64(0)) { $0 + $1.size })).font(
                        .footnote)
                    MainButton("download", "Скачать рекомендуемые") {
                        lib.models.install(selected, wifi: wifi)
                    }.disabled(busy)
                }
            }
        }.padding(.horizontal, 22)
            .safeAreaInset(edge: .bottom, spacing: 0) { if !models { SledDock(settings: $settings) } }
            .modifier(Exporter(visible: $export, memo: nil))
            .fileImporter(isPresented: $restore, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    Task { await lib.restore(url) }
                } catch { lib.error = error.localizedDescription }
            }
            .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
                do {
                    if let model {
                        let url = try result.get()
                        lib.models.install([model], wifi: wifi, source: url)
                    }
                } catch { lib.error = error.localizedDescription }
            }
    }
    var busy: Bool { lib.running != nil || lib.models.active != nil || lib.capture.active }
    var recommended: [Model] {
        lib.models.list.filter { !lib.models.has($0.id) && ($0.id != "notes" || mode == Mode.local.rawValue) }
    }
    @ViewBuilder var preferences: some View {
        Text("Режим новых записей").font(.lora(23))
        ForEach(Mode.allCases, id: \.self) { option in
            Button {
                mode = option.rawValue
            } label: {
                HStack(spacing: 16) {
                    SledIcon(option == .local ? "local" : "hybrid", 28)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(option.rawValue).fontWeight(.semibold)
                        Text(
                            option == .local
                                ? "Запись, текст и анализ остаются на устройстве."
                                : "В ChatGPT можно передать только выбранный текст с отдельного разрешения."
                        ).font(.subheadline).foregroundStyle(Color.muted)
                    }.multilineTextAlignment(.leading)
                    Spacer()
                    if mode == option.rawValue { SledIcon("done") }
                }.padding(.vertical, 8)
            }.accessibilityAddTraits(mode == option.rawValue ? .isSelected : [])
            Rule()
        }
        Text("На устройстве").font(.lora(23))
        Button {
            models = true
        } label: {
            HStack {
                SledIcon("models")
                Text("Модели")
                Spacer()
                Text("\(lib.models.list.filter{lib.models.has($0.id)}.count) из 3")
                SledIcon("next")
            }.frame(minHeight: 48)
        }
        Picker("Язык речи", selection: $ru) {
            Text("Авто").tag(false)
            Text("Русский").tag(true)
        }.pickerStyle(.segmented)
        Rule()
        Text("ChatGPT").font(.lora(23))
        ChatSettings(chat: lib.chat)
        Rule()
        Text("Хранение").font(.lora(23))
        Toggle(
            "Face ID или код iPhone",
            isOn: Binding(
                get: { lock },
                set: { value in
                    Task {
                        do {
                            let allowed = try await LAContext().evaluatePolicy(
                                .deviceOwnerAuthentication, localizedReason: "Изменить защиту записей")
                            if allowed { lock = value }
                        } catch { lib.error = "Не удалось подтвердить личность" }
                    }
                })
        ).frame(minHeight: 44)
        Text(
            "При удалении приложения записи исчезнут. Перед переустановкой сохраните резервную копию. Автоматическая копия в iCloud отключена."
        ).font(.subheadline).foregroundStyle(Color.muted)
        Button("Сохранить резервную копию") { export = true }.frame(minHeight: 44).disabled(
            lib.capture.active)
        Button("Восстановить из файла .sled") { restore = true }.frame(minHeight: 44).disabled(
            lib.capture.active)
        Rule()
        Toggle("Диагностика", isOn: $diagnostics).frame(minHeight: 44)
        if diagnostics {
            Text("До первого обновления уровня звука · \(lib.metrics.count) замеров за сеанс").font(
                .subheadline)
            if let last = lib.metrics.last { Text("\(Int(last)) мс") }
            Button("Экспорт диагностики") { Task { await lib.export(nil, kind: "Диагностика") } }.frame(
                minHeight: 44)
        }
    }
    @ViewBuilder var packages: some View {
        let manager = lib.models!
        Text("Модели скачиваются только по вашей команде. После установки они работают без интернета.")
            .foregroundStyle(Color.muted)
        Toggle("Только Wi-Fi", isOn: $wifi).disabled(manager.active != nil).frame(minHeight: 44)
        ForEach(manager.list) { p in
            if p.id != "voices" {
                Text(p.id == "speech" ? "Речь и голоса" : "Локальный анализ").font(.lora(23))
            }
            HStack(spacing: 14) {
                SledIcon(p.id == "speech" ? "voice" : p.id == "notes" ? "summary" : "people", 28)
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.label).fontWeight(.semibold)
                    Text(p.purpose + " · " + bytes(p.size)).font(.footnote)
                    Text(p.engine + " · " + String(p.version.prefix(8))).font(.caption).foregroundStyle(
                        Color.muted)
                }
                Spacer()
                if manager.has(p.id) {
                    SledIcon("done").accessibilityHidden(false).accessibilityLabel("Установлено")
                }
            }
            if manager.active == p.id {
                ProgressView(value: min(1, Double(manager.progress) / Double(p.size)))
                Text(bytes(manager.progress) + " · " + bytes(manager.speed) + "/с").font(.footnote)
                HStack {
                    Button(manager.paused ? "Продолжить" : "Пауза") { manager.pause() }.frame(minHeight: 44)
                    Spacer()
                    Button("Отмена") { manager.cancel() }.frame(minHeight: 44)
                }
            } else if manager.has(p.id) {
                Button("Удалить модель", role: .destructive) { manager.remove(p) }.disabled(busy).frame(
                    minHeight: 44)
            } else {
                HStack {
                    Button("Скачать") { manager.install([p], wifi: wifi) }.frame(minHeight: 44)
                    Spacer()
                    Button("Из папки") {
                        model = p
                        chooseFolder = true
                    }.frame(minHeight: 44)
                }.disabled(busy).foregroundStyle(Color.clay)
            }
            Rule()
        }
        Text(manager.message).font(.subheadline).foregroundStyle(Color.muted)
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
struct Exporter: ViewModifier {
    @Environment(Library.self) var lib
    @Binding var visible: Bool
    let memo: Memo?
    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Файлы могут содержать личные данные. Экспортировать?", isPresented: $visible,
            titleVisibility: .visible
        ) {
            ForEach(memo == nil ? ["Резервная копия"] : ["Аудио", "Текст", "Конспект", "JSON"], id: \.self) {
                kind in
                Button(kind) { Task { await lib.export(memo, kind: kind) } }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { lib.share != nil }, set: { if !$0 { lib.clearShare() } })) {
            if let url = lib.share { ShareSheet(url: url) }
        }
    }
}
extension Library {
    func clearShare() {
        if let share { try? fm.removeItem(at: share.deletingLastPathComponent()) }
        share = nil
    }
    func export(_ memo: Memo?, kind: String) async {
        let dir = URL.temporaryDirectory.appendingPathComponent("sled-" + UUID().uuidString)
        do {
            try protectedFolder(dir)
            let db = vault!
            if let m = memo {
                let root = db.folder(m.id)
                let output = dir.appendingPathComponent("След")
                switch kind {
                case "Аудио":
                    if let p = m.parts.first, m.parts.count == 1 {
                        let u = root.appendingPathComponent(p.name)
                        let target = output.appendingPathExtension(u.pathExtension)
                        try await Task.detached { try fm.copyItem(at: u, to: target) }.value
                        share = target
                    } else {
                        let c = try await AudioFiles.composition(m, dir: root)
                        guard
                            let exporter = AVAssetExportSession(
                                asset: c, presetName: AVAssetExportPresetAppleM4A)
                        else { throw Issue("Не удалось создать файл") }
                        let target = output.appendingPathExtension("m4a")
                        try await exporter.export(to: target, as: .m4a)
                        share = target
                    }
                case "JSON":
                    let target = output.appendingPathExtension("json")
                    try JSONEncoder().encode(m).write(to: target)
                    share = target
                default:
                    var text = m.title + "\n"
                    if kind == "Текст" {
                        for l in m.lines {
                            text +=
                                "\n" + clock(l.start) + " " + (l.speaker.flatMap { m.names[$0] } ?? l.alias)
                                + " · " + l.text + "\n"
                        }
                    } else {
                        guard let report = m.result?.report else { throw Issue("Конспект ещё не готов") }
                        for (section, items) in [
                            ("Коротко", report.summary), ("Решения", report.decisions),
                            ("Задачи", report.tasks), ("Вопросы", report.questions),
                        ] {
                            text += "\n" + section + "\n"
                            for p in items { text += clock(m.time(p.refs) ?? 0) + " " + p.text + "\n" }
                        }
                    }
                    let target = output.appendingPathExtension("txt")
                    try text.write(to: target, atomically: true, encoding: .utf8)
                    share = target
                }
            } else if kind == "Диагностика" {
                let target = dir.appendingPathComponent("metrics.json")
                try JSONEncoder().encode(["firstLevelMs": metrics]).write(to: target)
                share = target
            } else {
                let target = dir.appendingPathComponent("След.sled")
                try await Task.detached {
                    var list = [Memo]()
                    for id in try await db.ids() {
                        let m = try await db.load(id)
                        if !m.parts.isEmpty { list.append(m) }
                    }
                    guard !list.isEmpty else { throw Issue("Нет записей") }
                    try Archive.pack(list, root: db.root, to: target)
                }.value
                share = target
            }
        } catch {
            try? fm.removeItem(at: dir)
            self.error = error.localizedDescription
        }
    }
    func restore(_ url: URL) async {
        let db = vault!
        do {
            try await Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let stage = db.root.appendingPathComponent("restore-" + UUID().uuidString)
                defer { try? fm.removeItem(at: stage) }
                try freeSpace(db.root, Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
                let list = try Archive.unpack(url, into: stage)
                for m in list {
                    let dir = stage.appendingPathComponent(m.id.uuidString)
                    for p in m.parts {
                        let actual = try AudioFiles.inspect(dir.appendingPathComponent(p.name), full: false)
                        guard abs(actual.seconds - p.seconds) < 0.1 else {
                            throw Issue("Длительность не совпадает")
                        }
                    }
                }
                for m in list {
                    try fm.moveItem(at: stage.appendingPathComponent(m.id.uuidString), to: db.folder(m.id))
                    try await db.index(m)
                }
            }.value
            await reload()
            self.error = "Записи восстановлены как новые копии."
        } catch { self.error = error.localizedDescription }
    }
}
