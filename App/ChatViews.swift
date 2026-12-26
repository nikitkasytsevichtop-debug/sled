import ChatBridge
import Domain
import Storage
import SwiftUI

struct ChatSettings: View {
    let chat: ChatService
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Вход в системном браузере. Для анализа нужно разрешить использование плана ChatGPT. Каждую отправку вы подтверждаете отдельно."
            ).font(.subheadline).foregroundStyle(Color.muted)
            if let name = chat.activeName {
                Text(name).fontWeight(.semibold)
                if chat.allowed {
                    if !chat.models.isEmpty {
                        Picker(
                            "Модель",
                            selection: Binding(get: { chat.selected ?? "" }, set: { chat.select($0) })
                        ) {
                            if chat.selected == nil { Text("Выберите модель").tag("") }
                            ForEach(chat.models) { item in Text(item.display_name).tag(item.slug) }
                        }.pickerStyle(.menu).disabled(chat.busy || chat.sending)
                    }
                    Button("Обновить список моделей") { Task { await chat.refresh() } }
                        .frame(minHeight: 44).disabled(chat.busy || chat.sending)
                } else {
                    Text("ChatGPT недоступен для анализа. Нет разрешения на использование плана.").font(
                        .subheadline)
                }
            }
            if chat.busy {
                ProgressView()
                if chat.waitingForLogin {
                    Button("Отменить вход") { chat.cancelLogin() }.frame(minHeight: 44)
                }
            } else {
                ForEach(chat.accounts) { account in
                    Button(account.id == chat.activeID ? "Войти заново" : "Войти · " + account.label) {
                        Task { await chat.login(existing: account.id) }
                    }.frame(minHeight: 44).disabled(chat.sending)
                }
                Button(chat.accounts.isEmpty ? "Продолжить с ChatGPT" : "Добавить аккаунт ChatGPT") {
                    Task { await chat.login() }
                }.frame(minHeight: 44).foregroundStyle(Color.clay).disabled(chat.sending)
                if chat.activeID != nil {
                    Button("Выйти из ChatGPT") { Task { await chat.logout() } }.frame(minHeight: 44)
                }
            }
            if !chat.status.isEmpty { Text(chat.status).font(.subheadline).accessibilityLabel(chat.status) }
            Text(
                "Доступ зависит от аккаунта и региона. Лимит Plus за пять часов общий для подключённых приложений. Управлять доступом можно в настройках ChatGPT."
            ).font(.footnote).foregroundStyle(Color.muted)
        }
    }
}

struct ChatAction: View {
    let m: Memo, chat: ChatService, settings: () -> Void
    @State private var review: Presentation?
    private struct Presentation: Identifiable {
        let id = UUID(), memo: Memo, destination: Destination
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let choice = chat.destination {
                Button("Проверить текст для ChatGPT") {
                    review = Presentation(memo: m, destination: choice)
                }.disabled(chat.busy || chat.sending).frame(minHeight: 44).foregroundStyle(Color.clay)
                Text(choice.model.display_name + " · " + choice.account).font(.footnote).foregroundStyle(
                    Color.muted)
            } else {
                if chat.allowed {
                    Button("Загрузить модели ChatGPT") { Task { await chat.refresh() } }.frame(minHeight: 44)
                        .disabled(chat.busy)
                    if !chat.status.isEmpty { Text(chat.status).font(.footnote) }
                }
                Button(chat.allowed ? "Выбрать модель в настройках" : "Подключить ChatGPT", action: settings)
                    .frame(minHeight: 44)
            }
        }.sheet(item: $review) { p in
            ReviewSheet(m: p.memo, chat: chat, choice: p.destination)
        }
    }
}

@MainActor @Observable private final class TransferProgress {
    var part = 0
    var failure = ""
    var task: Task<Void, Never>?
}

private struct ReviewSheet: View {
    @Environment(Library.self) var lib
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    let m: Memo, chat: ChatService, choice: Destination
    @State private var excluded = Set<String>()
    @State private var transfer = TransferProgress()
    var busy: Bool { transfer.task != nil }
    var body: some View {
        let draft = Review(memo: m, excluding: excluded, model: choice.model.slug)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Перед отправкой").font(.lora(24))
                Spacer()
                Button("Отмена") {
                    cancel()
                    dismiss()
                }.frame(minHeight: 44)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("ChatGPT · " + choice.model.display_name).font(.headline)
                    Text(choice.account).foregroundStyle(Color.muted)
                    Text(
                        "Расходуется лимит плана ChatGPT. Передаются выбранные реплики с условными номерами говорящих. Аудио остаётся на iPhone. В тексте могут быть имена и личные данные. Отмена не отзывает уже переданные данные."
                    ).font(.subheadline)
                    Button(excluded.isEmpty ? "Снять выделение" : "Выбрать все") {
                        excluded = excluded.isEmpty ? Set(m.lines.map(\.id)) : []
                    }.frame(minHeight: 44)
                    ForEach(m.lines) { line in
                        Rule()
                        Button {
                            if !excluded.insert(line.id).inserted { excluded.remove(line.id) }
                        } label: {
                            HStack(alignment: .top, spacing: 14) {
                                SledIcon(excluded.contains(line.id) ? "task" : "done")
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(line.alias).font(.footnote).foregroundStyle(Color.muted)
                                    Text(verbatim: line.text)
                                }
                            }.multilineTextAlignment(.leading).frame(
                                maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityValue(excluded.contains(line.id) ? "Исключено" : "Выбрано")
                    }
                }
            }.disabled(busy)
            Text(
                "Реплики \(draft.lines.count) из \(m.lines.count) · \(bytes(Int64(draft.lines.reduce(0){$0+$1.text.utf8.count}))) · запросов \(draft.batches.count)"
            ).font(.footnote)
            if busy {
                ProgressView("Обработка · \(transfer.part) из \(draft.batches.count)")
            } else {
                if !transfer.failure.isEmpty {
                    Text(transfer.failure).font(.subheadline).foregroundStyle(Color.clay)
                }
                MainButton("hybrid", "Отправить текст") { submit(draft) }
                    .disabled(
                        draft.lines.isEmpty || chat.destination != choice || chat.busy || chat.sending
                            || phase != .active)
            }
        }.padding(20).background(Color.paper).foregroundStyle(Color.ink)
            .interactiveDismissDisabled(busy)
            .onDisappear { cancel() }
            .onChange(of: phase) { _, value in
                if value != .active {
                    cancel()
                    dismiss()
                }
            }
    }
    private func cancel() { transfer.task?.cancel() }
    private func submit(_ draft: Review) {
        guard !busy, let db = lib.vault, chat.destination == choice else { return }
        let tracker = transfer
        tracker.failure = ""
        tracker.part = 1
        tracker.task = Task { @MainActor in
            defer { tracker.task = nil }
            do {
                let client = chat.provider(for: choice) {
                    try await db.validateReview(draft)
                    try Task.checkCancellation()
                }
                let report = try await draft.analyze(with: client) { n in
                    await MainActor.run { tracker.part = n }
                }
                try Task.checkCancellation()
                guard lib.foreground, chat.destination == choice else { throw CancellationError() }
                let saved = try await db.commitHybrid(report, review: draft)
                if lib.current?.id == saved.id { lib.current = saved }
                await lib.reload()
                dismiss()
            } catch { tracker.failure = ChatService.message(error) }
        }
    }
}
