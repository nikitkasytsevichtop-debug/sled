import SwiftUI

/// The centre button resumes the existing recorder or starts a new one.
struct SledDock: View {
    @Environment(Library.self) private var lib
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Binding var settings: Bool

    var body: some View {
        HStack(spacing: 6) {
            destination("library", "Записи", active: !settings) {
                lib.current = nil
                lib.query = ""
                lib.favorites = false
                settings = false
            }
            Button {
                Task { await lib.start() }
            } label: {
                ZStack {
                    Circle().fill(Color.clay)
                    SledIcon(lib.capture.active ? "voice" : "record", 26, inverse: true, mono: true)
                }.frame(width: 52, height: 52)
            }
            .disabled(lib.capture.phase == .starting || lib.capture.phase == .finishing)
            .accessibilityLabel(lib.capture.active ? "К записи" : "Начать запись")
            destination("tune", "Настройки", active: settings) { settings = true }
        }
        .padding(6)
        .background {
            Capsule().fill(.regularMaterial)
            Capsule().fill(Color.paper.opacity(reduceTransparency ? 1 : 0.85))
        }
        .overlay { Capsule().stroke(Color.rule, lineWidth: 1) }
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: settings)
    }
    private func destination(_ icon: String, _ title: String, active: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            VStack(spacing: 3) {
                SledIcon(icon, 21)
                Text(title).font(.caption2.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.ink : Color.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: 88, height: 52)
                .background(active ? Color.chip : Color.clear, in: Capsule())
        }.accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }
}
