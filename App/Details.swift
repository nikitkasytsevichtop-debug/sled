import AVFoundation
import Domain
import Storage
import SwiftUI

struct Details: View {
    @Environment(Library.self) var lib
    let m: Memo, settings: () -> Void
    @State private var tab = "Итоги"
    @State private var draft = ""
    @State private var speaker = ""
    @State private var edit: Line?
    @State private var exports = false
    @State private var retry = false
    @State private var processing = false
    @State private var open = Set<String>()
    private var playing: Line? {
        m.lines.first { $0.start <= lib.player.position && $0.end > lib.player.position }
    }
    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack {
                    IconButton("back", "К записям") { lib.current = nil }
                    Spacer()
                    IconButton("export", "Экспорт") { exports = true }
                    IconButton("tune", "Обработка и модели", settings)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text(m.title).font(.lora()).padding(.top, 16)
                        #if DEBUG && targetEnvironment(simulator)
                            if m.source == "Тест интерфейса" {
                                Text("Тест интерфейса").font(.caption).foregroundStyle(Color.clay)
                            }
                        #endif
                        Text(
                            m.date.sledDate + " · " + clock(m.duration)
                        ).font(.footnote).foregroundStyle(Color.muted)
                        playback
                        if !m.marks.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(Array(m.marks.enumerated()), id: \.offset) { _, t in stamp(t) }
                                }
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 20) {
                                ForEach(["Итоги", "Текст", "Карта", "Задачи"], id: \.self) { section in
                                    Button {
                                        tab = section
                                    } label: {
                                        Text(section).foregroundStyle(
                                            tab == section ? Color.clay : Color.muted
                                        ).frame(minHeight: 48).overlay(alignment: .bottom) {
                                            if tab == section {
                                                Rectangle().fill(Color.clay).frame(height: 2)
                                            }
                                        }
                                    }.accessibilityAddTraits(tab == section ? .isSelected : [])
                                }
                            }
                        }
                        Rule()
                        if m.result?.revision != nil && m.result?.revision != m.revision {
                            Text("Итоги устарели после правок").foregroundStyle(Color.clay)
                        }
                        if tab == "Текст" {
                            if m.lines.isEmpty { Text("Расшифровки пока нет") }
                            ForEach(m.lines) { l in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            stamp(l.start)
                                            Text(l.speaker.flatMap { m.names[$0] } ?? l.alias).font(.footnote)
                                                .foregroundStyle(Color.muted)
                                        }
                                        Text(l.text).textSelection(.enabled)
                                    }
                                    Spacer()
                                    IconButton("edit", "Изменить реплику") {
                                        draft = l.text
                                        speaker = l.speaker.flatMap { m.names[$0] } ?? ""
                                        edit = l
                                    }
                                }.padding(8).background(
                                    playing?.id == l.id ? Color.chip : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10)
                                ).id(l.id)
                            }
                        } else if let result = m.result {
                            let r = result.report
                            switch tab {
                            case "Итоги":
                                Brief(memo: m, report: r)
                            case "Карта":
                                if r.topics.isEmpty { Text("Темы не выделены") }
                                ForEach(Array(r.topics.enumerated()), id: \.element.id) { i, t in
                                    HStack(alignment: .top, spacing: 16) {
                                        VStack(spacing: 4) {
                                            SledIcon(["idea", "time", "done", "question"][i % 4])
                                            Rectangle().fill(Color.rule).frame(width: 1)
                                        }.frame(width: 26)
                                        VStack(alignment: .leading, spacing: 6) {
                                            if let time = m.time(t.refs) { stamp(time) }
                                            Button(t.title) {
                                                if !open.insert(t.id).inserted { open.remove(t.id) }
                                            }.fontWeight(.semibold).multilineTextAlignment(.leading).frame(
                                                minHeight: 44)
                                            Text(t.text).foregroundStyle(Color.muted)
                                            if open.contains(t.id) {
                                                group(
                                                    "Решения",
                                                    r.decisions.filter {
                                                        !Set($0.refs).isDisjoint(with: t.refs)
                                                    }, "done")
                                                group(
                                                    "Вопросы",
                                                    r.questions.filter {
                                                        !Set($0.refs).isDisjoint(with: t.refs)
                                                    }, "question")
                                                ForEach(m.lines.filter { t.refs.contains($0.id) }) { l in
                                                    Button {
                                                        lib.player.seek(l.start)
                                                    } label: {
                                                        Text(clock(l.start) + "  " + l.text)
                                                            .multilineTextAlignment(.leading).frame(
                                                                minHeight: 44)
                                                    }
                                                }
                                                forRelated(t, r, proxy)
                                            }
                                        }.padding(.bottom, 16)
                                    }.id(t.id)
                                }
                            default:
                                if r.tasks.isEmpty { Text("Нет подтверждённых задач") }
                                ForEach(Array(r.tasks.enumerated()), id: \.offset) { index, t in
                                    HStack {
                                        Button {
                                            Task {
                                                await lib.edit(m.id, .toggleTask(t.key))
                                            }
                                        } label: {
                                            HStack {
                                                SledIcon(m.done.contains(t.key) ? "done" : "task")
                                                VStack(alignment: .leading) {
                                                    Text(t.text).strikethrough(m.done.contains(t.key))
                                                    Text(
                                                        [t.owner, t.dueText].compactMap { $0 }.joined(
                                                            separator: " · ")
                                                    ).font(.footnote)
                                                }
                                            }.frame(minHeight: 44).multilineTextAlignment(.leading)
                                        }.accessibilityIdentifier("task-\(index)")
                                            .accessibilityLabel(
                                                [t.text, t.owner, t.dueText].compactMap { $0 }.joined(
                                                    separator: ", ")
                                            )
                                            .accessibilityValue(
                                                m.done.contains(t.key) ? "Выполнено" : "Не выполнено")
                                        Spacer()
                                        if let time = m.time(t.refs) { stamp(time) }
                                    }
                                }
                            }
                        } else {
                            Text("Обработка").font(.lora(23))
                            if !lib.models.has("speech") || (m.mode == .local && !lib.models.has("notes")) {
                                Button("Открыть модели") { settings() }.foregroundStyle(Color.clay).frame(
                                    minHeight: 44)
                            }
                        }
                        if let result = m.result, !m.pending {
                            if !m.status.hasPrefix("Итоги готовы") && !m.status.hasPrefix("Пример ·")
                                && m.revision == result.revision
                            {
                                Text(m.status).font(.footnote).foregroundStyle(Color.clay)
                            }
                            BriefSection(title: "Обработка", expanded: $processing) {
                                Text(
                                    "\(result.mode.rawValue) · \(result.model) · \(result.date.sledDate) · редакция \(result.revision)"
                                )
                                .font(.footnote).foregroundStyle(Color.muted)
                                actions
                            }
                        } else {
                            Rule()
                            actions
                        }
                    }.id(tab).padding(.bottom, 28)
                }
                if tab == "Текст", let playing {
                    Button("К текущей реплике") { proxy.scrollTo(playing.id, anchor: .center) }.frame(
                        minHeight: 44)
                }
            }.padding(.horizontal, 22)
        }
        .task(id: m.id) {
            do {
                if !lib.capture.active { try await lib.player.prepare(m, dir: lib.vault.folder(m.id)) }
            } catch is CancellationError {} catch { lib.error = "Не удалось открыть плеер" }
        }
        .onDisappear { lib.player.clear() }
        .alert(
            "Правка реплики", isPresented: Binding(get: { edit != nil }, set: { if !$0 { edit = nil } }),
            presenting: edit
        ) { l in
            TextField("Текст", text: $draft)
            if l.speaker != nil { TextField("Имя говорящего", text: $speaker) }
            Button("Сохранить") {
                Task {
                    await lib.mutate(m.id) { value in
                        if let index = value.lines.firstIndex(where: { $0.id == l.id }) {
                            value.lines[index].text = draft.trimmed
                        }
                        if let id = l.speaker {
                            value.names[id] = speaker.trimmed.isEmpty ? nil : speaker.trimmed
                        }
                        value.invalidate()
                    }
                }
            }.disabled(draft.trimmed.isEmpty)
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog(
            "Новая расшифровка заменит текст, правки и итоги этой записи.", isPresented: $retry,
            titleVisibility: .visible
        ) {
            Button("Распознать по-русски", role: .destructive) {
                Task { await lib.schedule(m.id, russian: true) }
            }
        }
        .modifier(Exporter(visible: $exports, memo: m))
    }
    var playback: some View {
        HStack {
            IconButton(lib.player.playing ? "pause" : "play", lib.player.playing ? "Пауза" : "Слушать") {
                lib.player.toggle(m.duration)
            }
            GeometryReader { g in
                Wave(values: m.parts.flatMap(\.peaks), fraction: lib.player.position / max(m.duration, 0.01))
                    .contentShape(Rectangle()).gesture(
                        DragGesture(minimumDistance: 0).onEnded { v in
                            lib.player.seek(
                                m.duration * Double(max(0, min(1, v.location.x / max(1, g.size.width)))))
                        })
            }.frame(height: 60).accessibilityElement().accessibilityLabel("Перемотка")
                .accessibilityAdjustableAction { d in
                    lib.player.seek(min(m.duration, lib.player.position + (d == .increment ? 10 : -10)))
                }
            Text(clock(lib.player.position)).font(.footnote).monospacedDigit()
        }.disabled(!lib.player.ready).padding(.vertical, 8)
    }
    @ViewBuilder var actions: some View {
        ForEach(Array(m.interruptions.enumerated()), id: \.offset) { _, note in
            Text(note).font(.footnote).foregroundStyle(Color.clay)
        }
        if m.pending {
            HStack {
                if lib.running == m.id { SledIcon("processing") }
                Text(lib.suspended ? "Продолжим при открытии" : lib.running == m.id ? lib.progress : m.status)
            }
            Button("Отменить обработку") { Task { await lib.mutate(m.id) { $0.status = "Отменено" } } }.frame(
                minHeight: 44)
            if lib.suspended { Button("Продолжить") { lib.resumeWork() }.frame(minHeight: 44) }
        } else {
            if m.result == nil { Text(m.status).foregroundStyle(Color.muted) }
            Button(
                m.spoken
                    ? "Повторить анализ на iPhone"
                    : m.mode == .hybrid ? "Расшифровать на iPhone" : "Обработать на iPhone"
            ) {
                Task { await lib.schedule(m.id, local: m.spoken) }
            }.frame(minHeight: 44).foregroundStyle(Color.clay)
            if m.spoken { Button("Новая расшифровка на русском") { retry = true }.frame(minHeight: 44) }
            if !m.lines.isEmpty && m.spoken {
                ChatAction(m: m, chat: lib.chat, settings: settings)
            }
        }
    }
    func stamp(_ t: Double) -> some View {
        Button {
            lib.player.seek(t)
        } label: {
            Text(clock(t)).font(.footnote).monospacedDigit().foregroundStyle(Color.clay).padding(
                .horizontal, 8
            ).padding(.vertical, 4).background(Color.chip, in: RoundedRectangle(cornerRadius: 6)).frame(
                minHeight: 44)
        }.accessibilityLabel("Слушать с \(clock(t))").disabled(!lib.player.ready)
    }
    @ViewBuilder func group(_ title: String, _ items: [Domain.Point], _ icon: String) -> some View {
        if !items.isEmpty {
            // A real container scopes row indices to one section in the parent lazy stack.
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.lora(22)).padding(.top, 8)
                ForEach(Array(items.enumerated()), id: \.offset) { _, p in
                    HStack {
                        SledIcon(icon, 22)
                        Text(p.text)
                        Spacer()
                        if let time = m.time(p.refs) { stamp(time) }
                    }
                }
            }
        }
    }
    @ViewBuilder func forRelated(_ t: Topic, _ report: Report, _ proxy: ScrollViewProxy) -> some View {
        ForEach(report.topics.filter { t.related.contains($0.id) }) { previous in
            Button("Ранее · " + previous.title) { proxy.scrollTo(previous.id, anchor: .top) }.frame(
                minHeight: 44)
        }
    }
}
