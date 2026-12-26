import Domain
import SwiftUI

extension Color {
    static func pair(_ day: Int, _ night: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let n = traits.userInterfaceStyle == .dark ? night : day
                return UIColor(
                    red: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                    blue: CGFloat(n & 255) / 255, alpha: 1)
            })
    }
    static let paper = pair(0xFBF9F3, 0x22211F), ink = pair(0x25231F, 0xFAF6EB),
        muted = pair(0x6D665C, 0xC0B9AD), clay = pair(0xB44925, 0xEF966F), rule = pair(0xE4DFD4, 0x43403A),
        chip = pair(0xF1EDE4, 0x33312D)
}
extension Font {
    static func lora(_ n: CGFloat = 26) -> Font {
        .custom("Lora-Regular", size: n, relativeTo: n > 30 ? .largeTitle : .title2)
    }
}
func clock(_ value: Double) -> String {
    let n = Int(min(999_999_999, max(0, value)))
    return n >= 3600
        ? String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        : String(format: "%02d:%02d", n / 60, n % 60)
}
struct SledIcon: View {
    let name: String, size: CGFloat
    var inverse: Bool
    var mono: Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var entered = false
    init(_ name: String, _ size: CGFloat = 24, inverse: Bool = false, mono: Bool = false) {
        self.name = name
        self.size = size
        self.inverse = inverse
        self.mono = mono
    }
    var body: some View {
        ZStack {
            Image(name + "-ink").resizable().foregroundStyle(inverse ? Color.paper : Color.ink)
            Image(name + "-accent").resizable().foregroundStyle(mono ? Color.paper : Color.clay)
                .scaleEffect(!reduce && !entered && ["done", "voice", "map"].contains(name) ? 0.75 : 1)
        }
        .frame(width: size, height: size).accessibilityHidden(true)
        .rotationEffect(.degrees(!reduce && entered && name == "processing" ? 360 : 0))
        .onAppear {
            if reduce {
                entered = true
            } else {
                withAnimation(
                    name == "processing"
                        ? .linear(duration: 2.4).repeatForever(autoreverses: false) : .easeOut(duration: 0.45)
                ) { entered = true }
            }
        }
    }
}
struct Touch: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).scaleEffect(
            configuration.isPressed && !reduce ? 0.96 : 1
        )
        .animation(
            reduce ? nil : .easeOut(duration: configuration.isPressed ? 0.09 : 0.18),
            value: configuration.isPressed
        )
        .opacity(enabled ? 1 : 0.45)
    }
}
struct IconButton: View {
    let icon: String, title: String, action: () -> Void
    init(_ icon: String, _ title: String, _ action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.action = action
    }
    var body: some View {
        Button(action: action) { SledIcon(icon).frame(width: 44, height: 44) }.accessibilityLabel(title)
    }
}
struct MainButton: View {
    let icon: String, title: String, action: () -> Void
    init(_ icon: String, _ title: String, _ action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SledIcon(icon, 26, inverse: true)
                Text(title).fontWeight(.semibold)
            }
            .padding(16).frame(maxWidth: .infinity, minHeight: 60).foregroundStyle(Color.paper).background(
                Color.ink, in: Capsule())
        }
        .padding(.vertical, 12)
    }
}
struct Rule: View { var body: some View { Rectangle().fill(Color.rule).frame(height: 1) } }
struct Wave: View {
    let values: [Float]
    var fraction = 1.0
    var body: some View {
        Canvas { ctx, size in
            let count = max(1, Int(size.width / 4))
            let step = size.width / CGFloat(count)
            for i in 0..<count {
                let start = i * values.count / count
                let end = min(values.count, max(start + 1, (i + 1) * values.count / count))
                let v = values[start..<end].max() ?? 0
                let h = max(2, size.height * CGFloat(v))
                let r = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: 2, height: h)
                ctx.fill(
                    Path(roundedRect: r, cornerRadius: 1),
                    with: .color(Double(i) / Double(count) < fraction ? .clay : .muted.opacity(0.38)))
            }
        }.accessibilityHidden(true)
    }
}

extension Date {
    var sledDate: String {
        formatted(
            .dateTime.day().month(.abbreviated).year().hour().minute().locale(Locale(identifier: "ru_RU")))
    }
}
