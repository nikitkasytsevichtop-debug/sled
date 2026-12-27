import Domain
import SwiftUI

struct Brief: View {
    let memo: Memo, report: Report
    @State private var decisions = false
    @State private var questions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !report.summary.isEmpty {
                Text("Коротко").font(.lora(24)).padding(.bottom, 12)
                BriefExcerpts(memo: memo, items: report.summary, limit: 3)
                Color.clear.frame(height: 18)
            }
            if report.summary.isEmpty && report.decisions.isEmpty && report.questions.isEmpty {
                Text(report.tasks.isEmpty ? "Нет подтверждённых выводов" : "См. вкладку «Задачи»")
                    .foregroundStyle(Color.muted).padding(.bottom, 16)
            }
            if !report.decisions.isEmpty {
                BriefSection(title: "Решения", count: report.decisions.count, expanded: $decisions) {
                    BriefExcerpts(memo: memo, items: report.decisions)
                }
            }
            if !report.questions.isEmpty {
                BriefSection(title: "Открытые вопросы", count: report.questions.count, expanded: $questions) {
                    BriefExcerpts(memo: memo, items: report.questions)
                }
            }
        }.padding(.top, 10)
    }
}

private struct BriefExcerpts: View {
    @Environment(Library.self) private var lib
    let memo: Memo, items: [Domain.Point]
    var limit: Int? = nil
    @State private var expanded = false
    private var visible: [Domain.Point] {
        guard let limit, !expanded else { return items }
        return Array(items.prefix(limit))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(visible.enumerated()), id: \.offset) { _, point in
                let time = memo.time(point.refs)
                Button {
                    if let time { lib.player.seek(time) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(verbatim: point.text).lineSpacing(5).frame(
                            maxWidth: .infinity, alignment: .leading)
                        if let time {
                            Text(clock(time)).font(.caption.monospacedDigit()).foregroundStyle(Color.clay)
                        }
                    }.frame(minHeight: 44, alignment: .top).multilineTextAlignment(.leading)
                }.disabled(time == nil || !lib.player.ready)
                    .accessibilityLabel(point.text)
                    .accessibilityHint(time.map { "Слушать с " + clock($0) } ?? "")
            }
            if let limit, items.count > limit {
                Button(expanded ? "Свернуть" : "Показать ещё · \(items.count-limit)") { expanded.toggle() }
                    .font(.subheadline).foregroundStyle(Color.clay).frame(minHeight: 44)
            }
        }
    }
}

struct BriefSection<Content: View>: View {
    let title: String
    var count: Int? = nil
    @Binding var expanded: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            Button {
                withAnimation(reduce ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Text(title).font(.body.weight(.medium))
                    Spacer()
                    if let count {
                        Text(String(count)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
                    }
                    SledIcon("next", 18).rotationEffect(.degrees(expanded ? 90 : 0))
                }.frame(minHeight: 56)
            }.accessibilityLabel(title).accessibilityValue(expanded ? "Развёрнуто" : "Свёрнуто")
            if expanded {
                VStack(alignment: .leading, spacing: 10) { content() }.padding(.bottom, 16)
            }
        }
    }
}
