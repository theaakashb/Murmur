import SwiftUI
import CoreText

enum Palette {
    static let ground = dyn(0xF4F4EF, 0x181818)
    static let pane = dyn(0xE5E9FF, 0x1C2238)
    static let ink = dyn(0x20221F, 0xF1F1EC)
    static let muted = dyn(0x50594E, 0xB4BCB1)
    static let blue = Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)
    static let card = dyn(0xFFFFFF, 0x202020)
    static let line = ink.opacity(0.14)
    private static func dyn(_ light: Int, _ dark: Int) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}
private extension UIColor {
    convenience init(hex: Int) { self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
}

enum Fonts {
    /// Fonts ship as plain resources and are registered at launch, so no Info.plist array is needed.
    static func register() {
        for name in ["DMSans", "InstrumentSerif-Regular"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }
    static func title(_ size: CGFloat = 32) -> Font { .custom("Instrument Serif", size: size, relativeTo: .largeTitle) }
    static func body(_ size: CGFloat = 16, _ weight: Font.Weight = .regular, relativeTo: Font.TextStyle = .body) -> Font {
        .custom("DM Sans", size: size, relativeTo: relativeTo).weight(weight)
    }
}

/// The five-bar mark from the Mac's DesignSystem (Logo.bars), on the 96-unit grid.
struct LogoBars: Shape {
    static let bars: [CGRect] = [
        CGRect(x: 14, y: 36, width: 9, height: 24), CGRect(x: 29, y: 14, width: 9, height: 68),
        CGRect(x: 44, y: 30, width: 9, height: 36), CGRect(x: 59, y: 22, width: 9, height: 52),
        CGRect(x: 74, y: 38, width: 9, height: 20),
    ]
    func path(in rect: CGRect) -> Path {
        Path { p in Self.bars.forEach { p.addRoundedRect(in: $0.applying(CGAffineTransform(scaleX: rect.width / 96, y: rect.height / 96)), cornerSize: CGSize(width: 1.5, height: 1.5)) } }
    }
}

struct PillButton: ButtonStyle {
    enum Kind { case ink, blue }
    var kind: Kind = .ink
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Fonts.body(17, .semibold)).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(kind == .blue ? Color.white : Palette.ground)
            // A capsule at one line; at large text sizes the label wraps and the corners stay clear of it.
            .background(kind == .blue ? Palette.blue : Palette.ink, in: RoundedRectangle(cornerRadius: 26))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

/// The small "i" that reveals the longer line.
struct InfoButton: View {
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown = true } label: { Image(systemName: "info.circle").foregroundStyle(Palette.muted).frame(minWidth: 44, minHeight: 44) }
            .accessibilityLabel("More information")
            .popover(isPresented: $shown) {
                Text(text).font(Fonts.body(15)).foregroundStyle(Palette.ink).padding().frame(maxWidth: 300).presentationCompactAdaptation(.popover)
            }
    }
}

/// Title, one short line and an optional info button.
struct Header: View {
    let title: String, line: String?, more: String?
    init(_ title: String, line: String? = nil, more: String? = nil) { self.title = title; self.line = line; self.more = more }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Fonts.title(34)).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            if line != nil || more != nil {
                HStack(spacing: 0) {
                    if let line { Text(line).font(Fonts.body(15)).foregroundStyle(Palette.muted) }
                    if let more { InfoButton(text: more) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Row: ViewModifier {
    var on = false
    func body(content: Content) -> some View {
        content.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Palette.pane : Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Palette.blue : Palette.line, lineWidth: 1))
    }
}
extension View { func row(on: Bool = false) -> some View { modifier(Row(on: on)) } }

/// The big mic, in the website's ink-and-blue-ribbon style: an ink outline mic with a blue ribbon looping through it.
struct MicIllustration: View {
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 120
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let ink = Palette.ink.opacity(0.9), blue = Palette.blue
            var ribbon = Path()
            ribbon.move(to: pt(8, 44)); ribbon.addCurve(to: pt(38, 40), control1: pt(18, 22), control2: pt(42, 24))
            ribbon.addCurve(to: pt(20, 80), control1: pt(34, 56), control2: pt(2, 62))
            ribbon.addCurve(to: pt(82, 82), control1: pt(38, 98), control2: pt(64, 92))
            let style = StrokeStyle(lineWidth: 7 * s, lineCap: .round, lineJoin: .round)
            var mic = Path()
            mic.addRoundedRect(in: CGRect(x: 54 * s, y: 18 * s, width: 24 * s, height: 44 * s), cornerSize: CGSize(width: 12 * s, height: 12 * s))
            mic.move(to: pt(46, 52)); mic.addCurve(to: pt(86, 52), control1: pt(46, 84), control2: pt(86, 84))
            mic.move(to: pt(66, 76)); mic.addLine(to: pt(66, 96)); mic.move(to: pt(54, 96)); mic.addLine(to: pt(78, 96))
            ctx.stroke(mic, with: .color(ink), style: StrokeStyle(lineWidth: 3.2 * s, lineCap: .round, lineJoin: .round))
            ctx.stroke(ribbon, with: .color(blue.opacity(0.9)), style: style)
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

/// A top-level screen in the Murmur look: serif title, one short line, ground colour, no system chrome.
struct Screen<Content: View>: View {
    let title: String, line: String?, more: String?
    @ViewBuilder var content: Content
    init(_ title: String, line: String? = nil, more: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.line = line; self.more = more; self.content = content() }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Header(title, line: line, more: more).padding(.bottom, 12)
                content
            }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
        }
        .background(Palette.ground.ignoresSafeArea()).scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct Rule: View { var body: some View { Rectangle().fill(Palette.line).frame(height: 1) } }

/// A ruled list row: hairline above, content centred in at least 48 points.
extension View {
    func ruledRow() -> some View { padding(.vertical, 10).frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Rule() } }
    /// Text input with a visible edge.
    func inputField() -> some View {
        font(Fonts.body(16)).foregroundStyle(Palette.ink).padding(.horizontal, 12).frame(minHeight: 48)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.muted.opacity(0.55), lineWidth: 1))
    }
}

/// "Label ... value ›" as in the mock-up; label and value wrap at large text sizes.
struct SettingRow: View {
    let label: String, value: String
    var chevron: String? = "chevron.right"
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(Fonts.body(16)).foregroundStyle(Palette.ink)
            Spacer(minLength: 8)
            Text(value).font(Fonts.body(16)).foregroundStyle(Palette.muted).multilineTextAlignment(.trailing)
            if let chevron { Image(systemName: chevron).font(.caption2).foregroundStyle(Palette.muted).accessibilityHidden(true) }
        }.contentShape(Rectangle())
    }
}
