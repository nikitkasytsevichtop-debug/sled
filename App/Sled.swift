import AVFoundation
import Domain
import Storage
import SwiftUI
import UniformTypeIdentifiers

@main struct SledApp: App {
    @State private var lib = Library.shared
    @Environment(\.scenePhase) var phase
    @State private var settings = false
    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.paper.ignoresSafeArea()
                if !lib.ready {
                    if lib.error.isEmpty {
                        ProgressView()
                    } else {
                        Button("Повторить запуск") { Task { await lib.boot() } }
                    }
                } else if lib.locked {
                    Button("Открыть с помощью Face ID или кода") { Task { await lib.unlock() } }.frame(
                        minHeight: 44)
                } else if lib.recorder {
                    RecordingView()
                } else if settings {
                    Settings(back: { settings = false })
                } else if let m = lib.current {
                    Details(m: m, settings: { settings = true }).id(m.id)
                } else {
                    Feed(settings: { settings = true })
                }
                if phase != .active { Color.paper.ignoresSafeArea().overlay(SledIcon("voice", 64)) }
            }
            .environment(lib).environment(\.locale, Locale(identifier: "ru_RU"))
            .buttonStyle(Touch()).foregroundStyle(Color.ink).tint(.clay)
            .task { await lib.boot() }
            .onOpenURL { url in if url.scheme == "sled" && lib.capture.active { lib.recorder = true } }
            .onChange(of: phase) { _, value in
                lib.foreground = value == .active
                if value == .background {
                    if UserDefaults.standard.bool(forKey: "lock") { lib.locked = true }
                    lib.hold()
                } else if value == .active {
                    lib.resumeWork()
                }
            }
            .onChange(of: lib.models?.active) { _, value in if value == nil { lib.pump() } }
            .onChange(of: lib.capture.phase) { _, p in if p == .paused { Task { await lib.live() } } }
            .onChange(of: lib.capture.levels.isEmpty) { old, new in
                if old && !new && UserDefaults.standard.bool(forKey: "diagnostics") {
                    lib.metrics.append(Date().timeIntervalSince(lib.startTime) * 1000)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                n in
                if let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    type == AVAudioSession.InterruptionType.began.rawValue
                {
                    Task { await lib.interrupt("Запись прервана системой") }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) {
                n in
                if let type = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                    [
                        AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
                        AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue,
                    ].contains(type)
                {
                    Task { await lib.interrupt("Источник звука изменился") }
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            ) { _ in lib.hold() }
            .onReceive(
                NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            ) { _ in lib.resumeWork() }
            .alert("Согласие на запись", isPresented: $lib.consent) {
                Button("Участники согласны") {
                    UserDefaults.standard.set(true, forKey: "consent")
                    Task { await lib.start() }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Перед записью убедитесь, что все участники согласны.")
            }
            .alert(
                "След", isPresented: Binding(get: { !lib.error.isEmpty }, set: { if !$0 { lib.error = "" } })
            ) {
                if AVAudioApplication.shared.recordPermission == .denied {
                    Button("Настройки iOS") {
                        UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    }
                }
                Button("Закрыть", role: .cancel) {}
            } message: {
                Text(lib.error)
            }
        }
    }
}
struct Feed: View {
    @Environment(Library.self) var lib
    let settings: () -> Void
    @State var importing = false
    @State var search = false
    @State var picking = false
    @State var selected = Set<UUID>()
    @State var removing: Row?
    @State var renaming: Row?
    @State var name = ""
    var body: some View {
        @Bindable var lib = lib
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                SledIcon("voice", 28)
                Spacer()
                IconButton("import", "Импортировать аудио") { importing = true }
                IconButton("search", "Поиск") {
                    search.toggle()
                    if !search { lib.query = "" }
                }
                IconButton("tune", "Настройки", settings)
            }
            .padding(.top, 4)
            HStack {
                Text("Записи").font(.lora(36))
                Spacer()
                if !lib.rows.isEmpty || picking || lib.favorites {
                    IconButton(
                        lib.favorites ? "library" : "bookmark", lib.favorites ? "Все записи" : "Избранное"
                    ) { lib.favorites.toggle() }
                    Button(picking ? "Отмена" : "Выбрать") {
                        picking.toggle()
                        selected = []
                    }.font(.subheadline).frame(minHeight: 44)
                }
            }.padding(.vertical, 12)
            if search {
                TextField("Название, реплика или итог", text: $lib.query).padding(12).background(
                    Color.chip, in: RoundedRectangle(cornerRadius: 12))
            }
            if lib.rows.isEmpty {
                Spacer()
                VStack(spacing: 20) {
                    SledIcon("voice", 84)
                    Text(
                        lib.query.isEmpty && !lib.favorites
                            ? "Начни запись или добавь аудиофайл" : "Записей не найдено"
                    ).font(.lora(23)).multilineTextAlignment(.center)
                    Button("Добавить аудиофайл") { importing = true }.foregroundStyle(Color.clay).frame(
                        minHeight: 44)
                }.padding(16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lib.rows.enumerated()), id: \.element.id) { i, r in
                            if i == 0 || !Calendar.current.isDate(r.date, inSameDayAs: lib.rows[i - 1].date) {
                                Text(day(r.date)).font(.lora(23)).padding(.top, 20).padding(.bottom, 8)
                            }
                            HStack(spacing: 12) {
                                Button {
                                    if picking {
                                        if !selected.insert(r.id).inserted { selected.remove(r.id) }
                                    } else {
                                        Task { await lib.show(r.id) }
                                    }
                                } label: {
                                    HStack(spacing: 16) {
                                        SledIcon(
                                            selected.contains(r.id)
                                                ? "done" : r.favorite ? "bookmark" : "voice", 28)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(r.title).fontWeight(.semibold).lineLimit(2)
                                            Text(
                                                r.date.formatted(
                                                    .dateTime.hour().minute().locale(
                                                        Locale(identifier: "ru_RU"))) + " · "
                                                    + clock(r.duration) + " · "
                                                    + (lib.running == r.id ? lib.progress : r.status)
                                            ).font(.footnote).foregroundStyle(Color.muted)
                                        }.multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }.padding(.vertical, 18)
                                }
                                if !picking {
                                    Menu {
                                        Button(r.favorite ? "Убрать из избранного" : "В избранное") {
                                            Task { await lib.edit(r.id, .favorite) }
                                        }
                                        Button("Переименовать") {
                                            name = r.title
                                            renaming = r
                                        }
                                        Button("Удалить", role: .destructive) { removing = r }
                                    } label: {
                                        SledIcon("more").frame(width: 44, height: 44)
                                    }.accessibilityLabel("Действия с записью")
                                }
                            }
                            Rule()
                        }
                        if lib.more {
                            Button("Показать ещё") { Task { await lib.nextPage() } }.frame(minHeight: 48)
                        }
                    }
                }.scrollDismissesKeyboard(.immediately)
            }
            if picking {
                MainButton("local", "Обработать на iPhone · \(selected.count)") {
                    let ids = selected
                    picking = false
                    selected = []
                    Task { for id in ids { await lib.schedule(id, local: true) } }
                }.disabled(selected.isEmpty)
            } else {
                MainButton("record", lib.capture.active ? "К записи" : "Начать запись") {
                    Task { await lib.start() }
                }
            }
        }.padding(.horizontal, 22)
            .task(id: lib.query) {
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { await lib.reload() }
            }
            .onChange(of: lib.favorites) { Task { await lib.reload() } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.mp3, .wav, .mpeg4Audio]) { result in
                do {
                    let url = try result.get()
                    Task { await lib.imported(url) }
                } catch { lib.error = error.localizedDescription }
            }
            .alert(
                "Удалить запись и все её данные?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { row in
                Button("Удалить", role: .destructive) { Task { await lib.delete(row.id) } }
                Button("Отмена", role: .cancel) {}
            }
            .alert(
                "Название",
                isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                presenting: renaming
            ) { row in
                TextField("Название", text: $name)
                Button("Сохранить") { Task { await lib.edit(row.id, .rename(name)) } }
                    .disabled(name.trimmed.isEmpty)
                Button("Отмена", role: .cancel) {}
            }
    }
    func day(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Сегодня" }
        if Calendar.current.isDateInYesterday(d) { return "Вчера" }
        return d.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU")))
    }
}
struct RecordingView: View {
    @Environment(Library.self) var lib
    var body: some View {
        let c = lib.capture
        let status = c.recording ? "Идёт запись" : c.phase == .paused ? "Пауза" : "Сохранение"
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        IconButton("back", "К записям") { lib.recorder = false }
                        Spacer()
                        Circle().fill(Color.clay).frame(width: 9, height: 9)
                        Text(status).foregroundStyle(Color.clay)
                        Spacer()
                        SledIcon("voice", 28).scaleEffect(x: 1, y: 0.6 + CGFloat(c.levels.last ?? 0))
                    }.padding(.top, 8)
                    Spacer(minLength: 24)
                    Text("Новая запись").font(.lora(27))
                    Text(clock(c.seconds)).font(.system(size: 58, weight: .regular)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6).accessibilityLabel(
                            "Длительность \(clock(c.seconds))")
                    Text(c.route).font(.footnote).foregroundStyle(Color.muted)
                    Wave(values: c.levels).frame(height: 150).padding(.vertical, 16)
                    Button {
                        c.mark()
                    } label: {
                        HStack {
                            SledIcon("bookmark")
                            Text("Поставить метку" + (c.marks > 0 ? " · \(c.marks)" : ""))
                        }.frame(minHeight: 48)
                    }.disabled(!c.recording)
                    if !c.warning.isEmpty { Text(c.warning).foregroundStyle(Color.clay) }
                    Spacer(minLength: 20)
                    HStack(spacing: 52) {
                        Button {
                            Task { await lib.togglePause() }
                        } label: {
                            VStack {
                                SledIcon(c.recording ? "pause" : "play", 28).frame(width: 76, height: 76)
                                    .background(Color.chip, in: Circle())
                                Text(c.recording ? "Пауза" : "Продолжить")
                            }
                        }
                        Button {
                            Task { await lib.stop() }
                        } label: {
                            VStack {
                                SledIcon("stop", 28, mono: true).frame(width: 76, height: 76).background(
                                    Color.clay, in: Circle())
                                Text("Готово")
                            }
                        }
                    }.font(.subheadline).disabled(c.phase == .finishing || c.phase == .starting)
                    Text("Аудио сохраняется на iPhone").font(.footnote).foregroundStyle(Color.muted).padding(
                        .vertical, 20)
                }.padding(.horizontal, 24).frame(minHeight: g.size.height)
            }
        }
    }
}
