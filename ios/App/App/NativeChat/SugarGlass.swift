import SwiftUI
import UIKit

// MARK: - 1129 糖玻璃 Sugar Glass
// 她定稿的预览：/root/workroom/pink-theme-1129/glass.html（build.py 生成），说明在 memory pink-gloss-theme-1129。
// 外圈是壁纸（默认 SugarWallDots 粉波点），中间一整块磨砂玻璃卡装聊天；顶栏、底栏的按钮是老 iOS 那种亮面糖果胶囊。
// 白天粉按钮；按月亮＝全屋黑夜，壁纸和玻璃里面不变，按钮整排换成银黑亮面（theme.sugarBlack）。
// 气泡是 12:42 那版果冻气泡换成她给的粉 / 灰（SugarBubbleHim / SugarBubbleHer，九宫格），她说「气泡不许动了」。

enum SugarPalette {
    struct Gloss {
        let g1, g2, g3, g4, border, fg: Color
        let fgShadow: Color
        let stripeA, stripeB: Color
    }

    private static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255, opacity: a)
    }

    // 预览 index.html 的 .v-pink / .v-black 原样搬过来
    static let pink = Gloss(g1: hex(0xFFC6DD), g2: hex(0xFFA8CC), g3: hex(0xFA8BBB), g4: hex(0xFFA3C8),
                            border: hex(0xEE88B3), fg: .white, fgShadow: Color(red: 190/255, green: 70/255, blue: 120/255, opacity: 0.35),
                            stripeA: hex(0xFF8DBF), stripeB: hex(0xFFB8D6))
    static let black = Gloss(g1: hex(0xF4F4F4), g2: hex(0xDCDCDC), g3: hex(0xC2C2C2), g4: hex(0xD8D8D8),
                             border: hex(0x9A9A9A), fg: hex(0x2A2A2A), fgShadow: Color.white.opacity(0.6),
                             stripeA: hex(0x3A3A3A), stripeB: hex(0x8A8A8A))

    static func gloss(_ theme: AlcoveTheme) -> Gloss { theme.sugarBlack ? black : pink }

    /// 玻璃里的字：名字 / 心跳 #5B4A55，模型那行 #9C8792，时间那行 #7D6170，输入框占位 #C0A8B4
    static let name = hex(0x5B4A55)
    static let soft = hex(0x9C8792)
    static let stamp = hex(0x7D6170)
    static let placeholder = hex(0xC0A8B4)
    static let ink = hex(0x3E343A)
    static let fieldBorder = hex(0xE9A3C2)
    static let heart = hex(0xF0659E)
}

/// 亮面糖果底：上半亮、中线一刀、下半深一点再回亮，顶上一片白高光，外面一圈描边
struct SugarGlossFill<S: InsettableShape>: View {
    let shape: S
    let gloss: SugarPalette.Gloss
    var on: Bool = false          // 开着（月亮那颗换成太阳时外面多一圈光）

    var body: some View {
        ZStack {
            shape.fill(LinearGradient(stops: [
                .init(color: gloss.g1, location: 0), .init(color: gloss.g2, location: 0.49),
                .init(color: gloss.g3, location: 0.51), .init(color: gloss.g4, location: 1),
            ], startPoint: .top, endPoint: .bottom))
            GeometryReader { g in
                // 预览里是 border-radius: inherit：圆按钮上是一片扁椭圆，胶囊上是一条小胶囊
                let shine = LinearGradient(colors: [Color.white.opacity(0.75), Color.white.opacity(0.08)],
                                           startPoint: .top, endPoint: .bottom)
                Group {
                    if g.size.width - g.size.height < 1 { Ellipse().fill(shine) } else { Capsule().fill(shine) }
                }
                .frame(width: max(0, g.size.width - 6), height: g.size.height * 0.45)
                .offset(x: 3, y: 2)
            }
            .allowsHitTesting(false)
            shape.strokeBorder(gloss.border, lineWidth: 1)
            shape.inset(by: 1).strokeBorder(Color.white.opacity(0.85), lineWidth: 0.5)
                .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
        }
        .shadow(color: Color(red: 160/255, green: 40/255, blue: 90/255, opacity: gloss.fg == .white ? 0.35 : 0.2), radius: 1, x: 0, y: 1)
        .overlay {
            if on {
                shape.strokeBorder(Color.white.opacity(0.7), lineWidth: 3).padding(-3)
                    .shadow(color: gloss.g2, radius: 5)
            }
        }
    }
}

/// 圆的亮面按钮（顶栏小房子、底栏那一排）：38 点
struct SugarRoundButton: View {
    let systemName: String
    let gloss: SugarPalette.Gloss
    var size: CGFloat = 38
    var on: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SugarRoundLabel(systemName: systemName, gloss: gloss, size: size, on: on)
        }
        .buttonStyle(.plain)
    }
}

struct SugarRoundLabel: View {
    let systemName: String
    let gloss: SugarPalette.Gloss
    var size: CGFloat = 38
    var on: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundColor(gloss.fg)
            .shadow(color: gloss.fgShadow, radius: 0, x: 0, y: -1)
            .frame(width: size, height: size)
            .background(SugarGlossFill(shape: Circle(), gloss: gloss, on: on))
            .contentShape(Circle())
    }
}

/// 胶囊亮面按钮（顶栏「菜单」、底栏「发送」）
struct SugarPillLabel: View {
    let text: String
    var systemName: String? = nil
    let gloss: SugarPalette.Gloss
    var height: CGFloat = 32
    var fontSize: CGFloat = 13.5
    var tint: Color? = nil      // 设置·气泡颜色里的「发送键」，她调过才换色（只换色相，亮面明暗不动）

    var body: some View {
        HStack(spacing: 5) {
            if let systemName {
                Image(systemName: systemName).font(.system(size: fontSize * 0.95, weight: .bold))
            }
            Text(text).font(.system(size: fontSize, weight: .bold, design: .rounded))
        }
        .foregroundColor(gloss.fg)
        .shadow(color: gloss.fgShadow, radius: 0, x: 0, y: -1)
        .padding(.horizontal, 13)
        .frame(height: height)
        .background {
            if let tint {
                SugarGlossFill(shape: Capsule(), gloss: gloss).overlay(tint.blendMode(.color)).compositingGroup().clipShape(Capsule())
            } else {
                SugarGlossFill(shape: Capsule(), gloss: gloss)
            }
        }
        .contentShape(Capsule())
    }
}

/// 果冻气泡：图一点不改，九宫格拉伸。边距照预览 index.html 的 .b.him / .b.her（border-width ＋ span 的负边距）：
/// 他：图四边 上 18.5 右 21.5 下 23 左 22.5，字离边 上 8.5 右 17.5 下 13 左 20.5
/// 她：图四边 上 18.5 右 22.5 下 23 左 21.5，字离边 上 8.5 右 20.5 下 13 左 17.5
struct SugarBubble<Content: View>: View {
    let isUser: Bool
    /// 设置·气泡颜色里她调过才有：只换色相和饱和度，图的明暗（高光、渐变、边框）原样
    var tint: Color? = nil
    /// 设置里「气泡上下留白」滑杆多出来（或少掉）的那点
    var extraV: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        let caps = isUser ? EdgeInsets(top: 18.5, leading: 21.5, bottom: 23, trailing: 22.5)
                          : EdgeInsets(top: 18.5, leading: 22.5, bottom: 23, trailing: 21.5)
        let pad = isUser ? EdgeInsets(top: 8.5, leading: 17.5, bottom: 13, trailing: 20.5)
                         : EdgeInsets(top: 8.5, leading: 20.5, bottom: 13, trailing: 17.5)
        let img = Image(isUser ? "SugarBubbleHer" : "SugarBubbleHim").resizable(capInsets: caps, resizingMode: .stretch)
        content()
            .padding(pad)
            .padding(.vertical, extraV)
            .frame(minWidth: caps.leading + caps.trailing + 2, minHeight: caps.top + caps.bottom + 2, alignment: .topLeading)
            .background {
                if let tint {
                    img.overlay(tint.blendMode(.color)).compositingGroup().mask(img)
                } else {
                    img
                }
            }
    }
}

/// 中间那块磨砂玻璃卡：系统薄雾材质（糊的就是底下那张壁纸）＋一层 22% 的白雾，
/// 不投影子（她：「下面的暗区比上面暗很多」），边上一道细亮白线、外面一圈极淡的粉灰、里面一圈淡亮
struct SugarGlassCard: View {
    var radius: CGFloat = 30

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(Color.white.opacity(0.22)))
            .overlay(shape.inset(by: 1.5).stroke(Color.white.opacity(0.22), lineWidth: 1))
            .overlay(shape.inset(by: 2).stroke(Color.white.opacity(0.35), lineWidth: 6).blur(radius: 5).clipShape(shape))
            .overlay(shape.strokeBorder(Color.white.opacity(0.88), lineWidth: 1.5))
            .overlay(shape.stroke(Color(red: 150/255, green: 105/255, blue: 125/255, opacity: 0.16), lineWidth: 1).padding(-0.5))
            .environment(\.colorScheme, .light)
    }
}

/// 上下文用量：粉白小胶囊进度条（斜条纹）＋「145k / 1m」
struct SugarContextBar: View {
    let ratio: Double
    let text: String
    let gloss: SugarPalette.Gloss

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white)
                    SugarStripes(a: gloss.stripeA, b: gloss.stripeB)
                        .frame(width: g.size.width * min(1, max(0, ratio)))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 0.5).offset(y: 0.5).mask(Capsule()))
                }
                .overlay(Capsule().strokeBorder(Color(red: 0xF0/255, green: 0xB2/255, blue: 0xCD/255), lineWidth: 1))
            }
            .frame(height: 7)
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(SugarPalette.soft)
                    .fixedSize()
            }
        }
        .frame(height: 16)
    }
}

private struct SugarStripes: View {
    let a: Color
    let b: Color
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(b))
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                p.addLine(to: CGPoint(x: x + size.height + 5, y: 0))
                p.addLine(to: CGPoint(x: x + 5, y: size.height))
                p.closeSubpath()
                ctx.fill(p, with: .color(a))
                x += 10
            }
        }
    }
}

extension Notification.Name {
    /// 糖玻璃底栏的电话 / 音乐按钮在 ChatView 里，拨号确认和音乐页归 RootView 管
    static let alcoveSugarCall = Notification.Name("alcoveSugarCall")
    static let alcoveSugarMusic = Notification.Name("alcoveSugarMusic")
}

/// 底栏的药盒：亮面圆按钮，装了药右上角一个小数字；点开药盒、长按清空（跟树屋顶栏那颗同一套 PillStore）
struct SugarPillButton: View {
    let gloss: SugarPalette.Gloss
    @ObservedObject private var store = PillStore.shared
    @State private var open = false

    var body: some View {
        SugarRoundLabel(systemName: "pills", gloss: gloss)
            .overlay(alignment: .topTrailing) {
                if store.count > 0 {
                    Text("\(store.count)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(SugarPalette.heart, in: Capsule())
                        .offset(x: 3, y: -3)
                        .transition(.opacity)
                }
            }
            .onTapGesture { open = true }
            .onLongPressGesture(minimumDuration: 0.45) {
                guard store.count > 0 else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await store.disarm() }
            }
            .animation(.easeInOut(duration: 0.2), value: store.count)
            .accessibilityLabel(store.count > 0 ? "药盒，装了\(store.count)颗" : "药盒")
            .task { store.start() }
            .sheet(isPresented: $open, onDismiss: { Task { await store.refresh() } }) {
                PillBoxSheet()
                    .presentationDetents([.fraction(0.64), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color(red: 0xFB/255, green: 0xFB/255, blue: 0xFA/255))
            }
    }
}

/// 顶栏名字下面那行：模型名（淡灰粉）＋他睡着时一个 💤
struct SugarModelLabel: View {
    let asleep: Bool
    @ObservedObject private var header = TreehouseHeaderModel.shared
    var body: some View {
        HStack(spacing: 4) {
            Text(header.model.isEmpty ? " " : header.model)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(SugarPalette.soft)
                .lineLimit(1)
            if asleep { Text("💤").font(.system(size: 10)) }
        }
    }
}

/// 顶栏心跳：粉心＋数字，没有框（她 #6369）
struct SugarHeartBadge: View {
    @ObservedObject private var header = TreehouseHeaderModel.shared
    var body: some View {
        if let bpm = header.bpm {
            HStack(spacing: 4) {
                Image(systemName: "heart.fill").font(.system(size: 11)).foregroundColor(SugarPalette.heart)
                Text("\(bpm)").font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(SugarPalette.name)
                    .lineLimit(1)
                    .fixedSize()
            }
            .fixedSize()
        }
    }
}

/// 糖玻璃的玻璃里面白天黑夜一个样：整个聊天页按浅色画（系统字色、材质都不跟着变黑）
struct SugarLightScheme: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.environment(\.colorScheme, .light) } else { content }
    }
}

/// 糖玻璃：消息收在玻璃卡里，左右各让出卡离屏幕边的 14（别的主题一个像素不动）
struct SugarScrollMargins: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.contentMargins(.horizontal, 14, for: .scrollContent) } else { content }
    }
}
