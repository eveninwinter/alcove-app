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
        /// 顶上那片亮光、里面那根细亮线的颜色：原来是白；调深了跟气泡深浅一样换成身子色浅一档（1130 #6622）
        var shine: Color = .white
    }

    private static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255, opacity: a)
    }

    // 预览 index.html 的 .v-pink / .v-black 原样搬过来
    static let pink = Gloss(g1: hex(0xFFC6DD), g2: hex(0xFFA8CC), g3: hex(0xFA8BBB), g4: hex(0xFFA3C8),
                            border: hex(0xEE88B3), fg: .white, fgShadow: Color(red: 190/255, green: 70/255, blue: 120/255, opacity: 0.35),
                            stripeA: hex(0xFF8DBF), stripeB: hex(0xFFB8D6))
    // 1130 #6517–6520 她：黑夜灰按钮暗一点、别雾蒙蒙——照她点头那张（截图上按 255·(x/255)^1.9 压中间调、顶上白高光不动）：
    // 原 F4 / DC / C2 / D8、描边 9A → EA / C1 / 98 / BA、描边 62
    static let black = Gloss(g1: hex(0xEAEAEA), g2: hex(0xC1C1C1), g3: hex(0x989898), g4: hex(0xBABABA),
                             border: hex(0x626262), fg: hex(0x2A2A2A), fgShadow: Color.white.opacity(0.6),
                             stripeA: hex(0x3A3A3A), stripeB: hex(0x8A8A8A))

    static func gloss(_ theme: AlcoveTheme) -> Gloss { theme.sugarBlack ? night : day }
    /// 1130 #6612–6621 按钮、头像框能挑的颜色＝409 里气泡能换成的那些：原样、灰、取色器网格的 12 列色系（SugarHue.choices）。
    /// 有颜色的跟 409 气泡换色一个办法：只拿色相，亮度照原来那套粉，亮面的样子不动；灰用银灰那套亮面
    /// 1130 #6622 按钮深浅：挑的颜色之外再调深浅，跟气泡深浅同一套（SugarHue.deepen）
    static var day: Gloss { SugarHue.deepen(dayBase, SugarHue.depth(SugarHue.buttonDepthKey)) }
    static var night: Gloss { SugarHue.deepen(nightBase, SugarHue.depth(SugarHue.buttonDepthKey)) }
    private static var dayBase: Gloss {
        guard let p = SugarHue.get(SugarHue.buttonKey) else { return pink }
        if SugarHue.isGray(p) { return SugarHue.grayGloss(p) }
        func t(_ c: Color) -> Color { SugarHue.setLum(p, SugarHue.lum(c)) }
        return Gloss(g1: t(pink.g1), g2: t(pink.g2), g3: t(pink.g3), g4: t(pink.g4), border: t(pink.border), fg: pink.fg,
                     fgShadow: t(pink.fgShadow), stripeA: t(pink.stripeA), stripeB: t(pink.stripeB))
    }
    /// 黑夜：挑了灰就是那个灰；挑了有颜色的，银黑按钮带一点那个色调（很淡，明暗不动）；没挑是原来的银黑
    private static var nightBase: Gloss {
        guard let p = SugarHue.get(SugarHue.buttonKey) else { return black }
        if SugarHue.isGray(p) { return SugarHue.grayGloss(p) }
        func t(_ c: Color, _ sat: Double) -> Color { SugarHue.tint(c, like: p, saturation: sat) }
        return Gloss(g1: t(black.g1, 0.10), g2: t(black.g2, 0.14), g3: t(black.g3, 0.18), g4: t(black.g4, 0.14),
                     border: t(black.border, 0.25), fg: black.fg, fgShadow: black.fgShadow,
                     stripeA: t(black.stripeA, 0.25), stripeB: t(black.stripeB, 0.2))
    }
    /// 头像框（白边＋外面一圈细线＋影子）：没挑＝原来的白边粉线；挑了＝白边换成那个颜色（有颜色的照原来粉线那套亮度），细线、影子跟着
    static var avatarRing: (ring: Color, line: Color, shadow: Color) {
        let r = avatarRingBase, d = SugarHue.depth(SugarHue.frameDepthKey)
        guard d > 0 else { return r }
        // 1130 #6622 头像框深浅：白边、细线一起按同一个比例压深（细线还是比白边深那么一点）
        let f = SugarHue.depthFactor(d)
        return (SugarHue.setLum(r.ring, SugarHue.lum(r.ring) * f), SugarHue.setLum(r.line, SugarHue.lum(r.line) * f), r.shadow)
    }
    private static var avatarRingBase: (ring: Color, line: Color, shadow: Color) {
        let line = Color(red: 0xF2/255, green: 0xA4/255, blue: 0xC6/255)
        let shadow = Color(red: 160/255, green: 60/255, blue: 100/255, opacity: 0.3)
        guard let p = SugarHue.get(SugarHue.frameKey) else { return (.white, line, shadow) }
        if SugarHue.isGray(p) { return (Color(white: min(1, SugarHue.lum(p) * 1.21)), Color(white: SugarHue.lum(p) * 0.8), Color.black.opacity(0.25)) }
        return (SugarHue.setLum(p, SugarHue.lum(pink.g1)), SugarHue.setLum(p, SugarHue.lum(line)),
                SugarHue.setLum(p, SugarHue.lum(shadow)).opacity(0.3))
    }

    /// 压在壁纸 / 玻璃上的字：名字 / 心跳 #5B4A55，模型那行 #9C8792；黑夜跟全屋按钮换成浅色（深色壁纸上看得清）
    static var name: Color { AlcoveAppearance.isDark ? hex(0xF4EEF2) : hex(0x5B4A55) }
    static var soft: Color { AlcoveAppearance.isDark ? hex(0xCDBFC8) : hex(0x9C8792) }
    /// 白色输入框里面的淡字（白天黑夜输入框都是白的，所以不变）
    static let fieldSoft = hex(0x9C8792)
    /// 时间那行 #7D6170，输入框占位 #C0A8B4
    static let stamp = hex(0x7D6170)
    static let placeholder = hex(0xC0A8B4)
    static let ink = hex(0x3E343A)
    // 输入框的粉边、粉心（未读点、角标）也算按钮那套颜色，跟着按钮转色相（1130 #6607）
    static var fieldBorder: Color { SugarHue.follow(hex(0xE9A3C2)) }
    static var heart: Color { SugarHue.follow(hex(0xF0659E)) }
}


/// 1130 #6591 她：「每个色系都只有一种，调节不了颜色深浅」。c9218af 让选的色连深浅一起吃，#6594 她：「特别丑，跟换色相的感觉完全不一样」
/// ——深色、艳色直接成了实心塑料。改回：颜色照旧只换色调（果冻的淡和亮还在），深浅单独一根滑杆往深里压。
/// 压法在 SugarBubbleBack.deep（#6595–6605 一张张对过图定的）。
/// 白天黑夜各一套，存在 msgColorSugar(.Night).depthUser / depthAI 底下，壁纸方案按前缀一起存
enum SugarDepth {
    static func key(user: Bool, dark: Bool = AlcoveAppearance.isDark) -> String {
        (dark ? "msgColorSugarNight." : "msgColorSugar.") + (user ? "depthUser" : "depthAI")
    }
    static func get(user: Bool, dark: Bool = AlcoveAppearance.isDark) -> Double {
        min(1, max(0, UserDefaults.standard.double(forKey: key(user: user, dark: dark))))
    }
    static func set(_ v: Double, user: Bool, dark: Bool = AlcoveAppearance.isDark) {
        if v < 0.005 { UserDefaults.standard.removeObject(forKey: key(user: user, dark: dark)) }
        else { UserDefaults.standard.set(min(1, v), forKey: key(user: user, dark: dark)) }
        MessagesPalette.bump()
    }
}

/// 1130 #6592 / #6606 她：聊天页按钮整体、头像框换颜色；「不要做调色盘」。#6612 她：能挑的就是 409 包里气泡能切换的那几个颜色
/// ＝苹果取色器网格那 12 列色系＋灰（不是我自己编的一圈色相）。存的是挑的那个颜色（hex），空＝原样；键挂在 msgColorSugar. 底下，壁纸方案按前缀一起存。
/// 输入框粉边、粉心、角标也跟着按钮走
enum SugarHue {
    static let buttonKey = "msgColorSugar.buttonColor"
    static let frameKey = "msgColorSugar.frameColor"
    static let buttonDepthKey = "msgColorSugar.buttonDepth"   // 1130 #6622 按钮、头像框深浅，0 原样 1 最深
    static let frameDepthKey = "msgColorSugar.frameDepth"
    static func depth(_ key: String) -> Double { min(1, max(0, UserDefaults.standard.double(forKey: key))) }
    static func setDepth(_ v: Double, _ key: String) {
        if v < 0.005 { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(min(1, v), forKey: key) }
        MessagesPalette.bump()
    }
    /// 深浅 → 身子亮度剩几成（跟气泡深浅同一条曲线：开头慢，30 只浅浅压一档）
    static func depthFactor(_ d: Double) -> Double { 1 - 0.9 * pow(d, 1.5) }
    /// 亮面按钮调深浅，跟气泡深浅（SugarBubbleBack.deep）同一套：中间那段颜色（g2）是身子，按深浅压；
    /// 比身子亮的（顶上那段、亮光、细亮线）换成身子色往白掺 k（30 起 0.6，过一半越深越收，0～30 从白慢慢过渡），比身子暗的按比例乘暗。
    /// 压深了字看不清就换白字（按钮没有单独调字色的地方）
    static func deepen(_ g: SugarPalette.Gloss, _ d: Double) -> SugarPalette.Gloss {
        guard d > 0 else { return g }
        let mid = max(0.01, lum(g.g2))
        let body = rgba(setLum(g.g2, mid * depthFactor(d)))
        let k = d < 0.3 ? 1 - 0.4 * d / 0.3 : 0.6 * (1 - 0.45 * pow(max(0, (d - 0.5) / 0.5), 1.2))
        let hl = (r: body.r + (1 - body.r) * k, g: body.g + (1 - body.g) * k, b: body.b + (1 - body.b) * k)
        func f(_ c: Color) -> Color {
            let l = lum(c), o = rgba(c)
            let a = min(1, max(0, (l - mid) / max(0.01, 1 - mid))), sh = min(1, l / mid)
            return Color(red: body.r * sh * (1 - a) + hl.r * a, green: body.g * sh * (1 - a) + hl.g * a,
                         blue: body.b * sh * (1 - a) + hl.b * a, opacity: o.a)
        }
        let dark = 0.3 * body.r + 0.59 * body.g + 0.11 * body.b < 0.5
        return SugarPalette.Gloss(g1: f(g.g1), g2: Color(red: body.r, green: body.g, blue: body.b), g3: f(g.g3), g4: f(g.g4),
                                  border: f(g.border), fg: dark ? .white : g.fg,
                                  fgShadow: dark ? Color.black.opacity(0.35) : g.fgShadow,
                                  stripeA: f(g.stripeA), stripeB: f(g.stripeB),
                                  shine: Color(red: hl.r, green: hl.g, blue: hl.b))
    }
    /// 一排：第一个原样（""），第二个灰（银灰那套亮面），后面是苹果取色器“网格”那页的 12 列色系——409 里气泡挑哪一列都只换成那一列的色相，
    /// 这里同样只拿色相，亮面照原来那套粉（#6612–6621）
    static let choices: [String] = ["", "#C1C1C1FF",
        "#00A1D8FF", "#0061FEFF", "#4D22B2FF", "#982ABCFF", "#B92D5DFF", "#FF4015FF",
        "#FF6A00FF", "#FFAB01FF", "#FCC700FF", "#FEFB41FF", "#D9EC37FF", "#76BB40FF"]
    static func get(_ key: String) -> Color? {
        guard let hex = UserDefaults.standard.string(forKey: key), !hex.isEmpty else { return nil }
        return Color(hexString: hex)
    }
    static func set(_ hex: String, _ key: String) {
        if hex.isEmpty { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(hex, forKey: key) }
        MessagesPalette.bump()
    }

    static func rgba(_ c: Color) -> (r: Double, g: Double, b: Double, a: Double) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a) else { return (1, 1, 1, 1) }
        return (min(1, max(0, Double(r))), min(1, max(0, Double(g))), min(1, max(0, Double(b))), Double(a))
    }
    static func lum(_ c: Color) -> Double { let v = rgba(c); return 0.3 * v.r + 0.59 * v.g + 0.11 * v.b }
    /// 白、灰、近黑这种没颜色的（三个通道差不到 8/255）
    static func isGray(_ c: Color) -> Bool { let v = rgba(c); return max(v.r, v.g, v.b) - min(v.r, v.g, v.b) < 8.0 / 255 }
    /// 拿 c 的色调、换成亮度 l（跟气泡换色 blendMode(.color) 同一套：SetLum + ClipColor）；透明度用 c 的
    static func setLum(_ c: Color, _ l: Double) -> Color {
        let o = rgba(c), d = l - (0.3 * o.r + 0.59 * o.g + 0.11 * o.b)
        var v = [o.r + d, o.g + d, o.b + d]
        let L = 0.3 * v[0] + 0.59 * v[1] + 0.11 * v[2], n = v.min()!, x = v.max()!
        if n < 0 { v = v.map { L + ($0 - L) * L / max(1e-6, L - n) } }
        if x > 1 { v = v.map { L + ($0 - L) * (1 - L) / max(1e-6, x - L) } }
        return Color(red: min(1, max(0, v[0])), green: min(1, max(0, v[1])), blue: min(1, max(0, v[2])), opacity: o.a)
    }
    /// 灰那几个的按钮：银灰那套亮面整体按挑的灰提亮 / 压暗（白→白亮面，近黑→黑亮面）；浅底深字、深底白字
    static func grayGloss(_ p: Color) -> SugarPalette.Gloss {
        let b = SugarPalette.black, k = lum(p) / lum(b.g2)
        func t(_ c: Color) -> Color { Color(white: min(1, lum(c) * k)) }
        let light = lum(p) > 0.65   // 深灰（8E8E93）上也用白字
        return SugarPalette.Gloss(g1: t(b.g1), g2: t(b.g2), g3: t(b.g3), g4: t(b.g4), border: t(b.border),
                                  fg: light ? b.fg : .white, fgShadow: light ? Color.white.opacity(0.6) : Color.black.opacity(0.35),
                                  stripeA: t(b.stripeA), stripeB: t(b.stripeB))
    }
    /// 输入框粉边、粉心这些跟着按钮：灰→同样亮的灰，有颜色的→那个色调、亮度不动
    static func follow(_ c: Color) -> Color {
        let f = depthFactor(depth(buttonDepthKey))   // 按钮调深了，粉边、粉心也跟着深
        guard let p = get(buttonKey) else { return f < 1 ? setLum(c, lum(c) * f) : c }
        if isGray(p) { return Color(white: lum(c) * f, opacity: rgba(c).a) }
        return setLum(p, lum(c) * f)
    }
    /// 设置页那一排小圆点：画挑了以后按钮 / 头像框真正变成的颜色（不画取色器里那个原色，免得点了对不上）
    static func swatch(_ hex: String, frame: Bool) -> (fill: Color, line: Color) {
        let pinkLine = Color(red: 0xF2/255, green: 0xA4/255, blue: 0xC6/255)
        let pk = SugarPalette.pink
        guard !hex.isEmpty, let c = Color(hexString: hex) else {
            return frame ? (Color.white, pinkLine) : (pk.g2, pk.border)
        }
        if isGray(c) {
            if frame { return (Color(white: min(1, lum(c) * 1.21)), Color(white: lum(c) * 0.8)) }
            let g = grayGloss(c)
            return (g.g2, g.border)
        }
        return frame ? (setLum(c, lum(pk.g1)), setLum(c, lum(pinkLine))) : (setLum(c, lum(pk.g2)), setLum(c, lum(pk.border)))
    }
    /// 灰上一层很淡的 like 的色调：明度原样，饱和度给定
    static func tint(_ c: Color, like p: Color, saturation: Double) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, bb: CGFloat = 0, a: CGFloat = 0
        UIColor(p).getHue(&h, saturation: &s, brightness: &bb, alpha: &a)
        var h2: CGFloat = 0, s2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard UIColor(c).getHue(&h2, saturation: &s2, brightness: &b2, alpha: &a2) else { return c }
        return Color(hue: Double(h), saturation: saturation, brightness: Double(b2), opacity: Double(a2))
    }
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
                let shine = LinearGradient(colors: [gloss.shine.opacity(0.75), gloss.shine.opacity(0.08)],
                                           startPoint: .top, endPoint: .bottom)
                Group {
                    if g.size.width - g.size.height < 1 { Ellipse().fill(shine) } else { Capsule().fill(shine) }
                }
                .frame(width: max(0, g.size.width - 6), height: g.size.height * 0.45)
                .offset(x: 3, y: 2)
            }
            .allowsHitTesting(false)
            shape.strokeBorder(gloss.border, lineWidth: 1)
            shape.inset(by: 1).strokeBorder(gloss.shine.opacity(0.85), lineWidth: 0.5)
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

/// 果冻气泡：1129 #6450 起用代码画（原来是九宫格图缩小拉伸：边发毛、四个角把最小高度卡死，上下留白和字号都调不动）。
/// 轮廓、颜色全是从 12:42 定稿那两张图（grey_c / purple_c）量出来的，量法和比对在 /root/workroom/sugar-fix-1129/（shape.py、bubble.js，预览跟这里同一组数）：
/// 两头是正半圆（半径＝单行气泡高的一半），多行时四个角还是这个半径；尾巴接在左下那段圆弧上（112.62°～149.3°），她的左右镜像。
/// 身子的明暗按原图正中那一列取色：上半截贴着顶、下半截贴着底，中间拉长。边框任何大小都是同一根细线。
struct SugarBubble<Content: View>: View {
    let isUser: Bool
    /// 设置·气泡颜色里她调过才有：只换色相和饱和度，明暗（高光、渐变、边框）原样
    var tint: Color? = nil
    /// 1130 #6594 深浅：0 原样，1 压到最深（SugarDepth）
    var depth: Double = 0
    /// 字离气泡上下边（设置里「气泡上下留白」，默认 7）
    var padV: CGFloat = 7
    /// 正文字号（设置里的字号），用来算单行气泡多高 → 两头半圆的半径
    var fontSize: CGFloat = 14
    @ViewBuilder let content: () -> Content

    static var padH: CGFloat { 15 }

    var body: some View {
        // 单行高＝一行字（SelectableMessageText 行距 5 也算进去，宁大勿小：大了会被气泡自己的半高截住，正好是胶囊）＋上下留白
        let font = UIFont(name: KakaoPackStore.shared.fontName ?? "", size: fontSize) ?? .systemFont(ofSize: fontSize)
        let radius = (font.lineHeight + 5 + padV * 2) / 2
        let tail = SugarBubbleShape.tailHeight(radius: radius)
        content()
            .padding(.horizontal, Self.padH)
            .padding(.vertical, padV)
            .frame(minWidth: radius * 2)
            .padding(.bottom, tail)
            .background(SugarBubbleBack(isUser: isUser, radius: radius, tint: tint, depth: depth))
    }
}

/// 气泡轮廓：rect 的最下面 tailHeight 那一截留给尾巴，上面是身子
struct SugarBubbleShape: Shape {
    let isUser: Bool
    let radius: CGFloat

    // 原图像素单位（单行身子高 260、半径 130），用的时候按 半径/130 缩
    private static let qa = 112.62, pa = 149.3
    static func tailHeight(radius: CGFloat) -> CGFloat { 23 * radius / 130 }

    func path(in rect: CGRect) -> Path {
        let tail = Self.tailHeight(radius: radius)
        let w = rect.width, h = max(1, rect.height - tail)
        let r = min(radius, h / 2, w / 2)
        let s = r / 130
        func t(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: h + y * s) }
        func on(_ c: CGPoint, _ deg: Double) -> CGPoint {
            CGPoint(x: c.x + r * CGFloat(cos(deg * .pi / 180)), y: c.y + r * CGFloat(sin(deg * .pi / 180)))
        }
        let bl = CGPoint(x: r, y: h - r)
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addRelativeArc(center: CGPoint(x: w - r, y: r), radius: r, startAngle: .degrees(-90), delta: .degrees(90))
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addRelativeArc(center: CGPoint(x: w - r, y: h - r), radius: r, startAngle: .degrees(0), delta: .degrees(90))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addRelativeArc(center: bl, radius: r, startAngle: .degrees(90), delta: .degrees(Self.qa - 90))
        p.addCurve(to: t(44, 21), control1: t(76, -4), control2: t(60, 10))
        p.addCurve(to: t(30, 17), control1: t(40, 24), control2: t(32, 23))
        p.addCurve(to: on(bl, Self.pa), control1: t(40, -6), control2: t(34.3, -38.2))
        p.addRelativeArc(center: bl, radius: r, startAngle: .degrees(Self.pa), delta: .degrees(180 - Self.pa))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addRelativeArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), delta: .degrees(90))
        p.closeSubpath()
        var m = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        if isUser { m = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.minX + w, ty: rect.minY) }
        return p.applying(m)
    }
}

/// 气泡的身子：渐变底＋两头里面一圈亮边＋最外一根细边框
struct SugarBubbleBack: View {
    let isUser: Bool
    let radius: CGFloat
    var tint: Color? = nil
    var depth: Double = 0

    private static func c(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    // (原图里的高度 / 260, 颜色)，正中那一列
    private static let him: [(CGFloat, UInt32)] = [
        (0.0308, 0xFBF9FC), (0.0462, 0xFFFFFF), (0.1, 0xFEFEFE), (0.1308, 0xFDFDFD), (0.1615, 0xF8F8F8), (0.1923, 0xF6F6F6),
        (0.2231, 0xF1F1F1), (0.2538, 0xEFEFEF), (0.2846, 0xEBEBEB), (0.9462, 0xEAEAEC), (0.9615, 0xEDECEF), (0.9692, 0xEAE6E9),
        (0.9769, 0xD6D2D5)]
    private static let her: [(CGFloat, UInt32)] = [
        (0.0231, 0xFDF2FB), (0.0308, 0xFBF1F9), (0.0462, 0xFBEFF6), (0.0692, 0xFEEDF7), (0.1, 0xFAE7F3), (0.1308, 0xF9E2EF),
        (0.1615, 0xF8E0F0), (0.1923, 0xF7DAEA), (0.2231, 0xF8D8EA), (0.2538, 0xF6D4EA), (0.2846, 0xF8D2E9), (0.3154, 0xF1D1E3),
        (0.3538, 0xF2D3E5), (0.4038, 0xF2D4E6), (0.4538, 0xF2D8E7), (0.5, 0xF4DAE8), (0.5462, 0xF4DAE9), (0.5962, 0xF5DEEC),
        (0.6462, 0xF8E1EE), (0.6923, 0xF9E4F0), (0.7385, 0xFAE8F2), (0.7846, 0xFBEBF5), (0.8308, 0xFDEDF7), (0.8769, 0xFDF0F9),
        (0.9154, 0xFCF2F8), (0.9462, 0xFEF2F9), (0.9615, 0xFFF0FC), (0.9692, 0xFAE9F7), (0.9769, 0xE9D6E6)]

    var body: some View {
        GeometryReader { g in
            let shape = SugarBubbleShape(isUser: isUser, radius: radius)
            let tail = SugarBubbleShape.tailHeight(radius: radius)
            let total = max(1, g.size.height), h = max(1, total - tail)
            let r = min(radius, h / 2, g.size.width / 2)
            let stops = (isUser ? Self.her : Self.him).map { (f, v) -> Gradient.Stop in
                let y = f < 0.5 ? f * 2 * r : h - (1 - f) * 2 * r
                return .init(color: Self.c(v), location: min(1, max(0, y / total)))
            }
            let w = max(1, g.size.width)
            let a = min(0.5, r / w), e = min(0.5, 1.3 * r / w)
            let rimMask = LinearGradient(stops: [
                .init(color: .white, location: 0), .init(color: .white, location: a),
                .init(color: .clear, location: e), .init(color: .clear, location: 1 - e),
                .init(color: .white, location: 1 - a), .init(color: .white, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
            let border = isUser ? Self.c(0xC0A0B4) : Self.c(0xBCB5BA)
            let band = isUser ? Self.c(0xD8BACB) : Self.c(0xD9D5D8)
            let rim = isUser ? Self.c(0xFFF0FC) : Color.white
            if depth > 0 {
                let d = Self.deep(isUser: isUser, tint: tint, depth: depth)
                let deepStops = d.stops.map { (f, col) -> Gradient.Stop in
                    let y = f < 0.5 ? f * 2 * r : h - (1 - f) * 2 * r
                    return .init(color: col, location: min(1, max(0, y / total)))
                }
                ZStack {
                    shape.fill(LinearGradient(stops: deepStops, startPoint: .top, endPoint: .bottom))
                    // 两头那圈、贴边细线：在底下原有的颜色上提亮 / 压暗一点（#6600 盖死颜色会把高光两头切出缺口）
                    ZStack {
                        shape.stroke(Color.white.opacity(0.108), lineWidth: 5)
                        shape.stroke(Color.black.opacity(0.1), lineWidth: 2.4)
                    }
                    .mask(rimMask)
                    .clipShape(shape)
                    shape.stroke(d.border, lineWidth: 2).clipShape(shape)
                }
                .clipShape(shape)
            } else {
                ZStack {
                    shape.fill(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
                    ZStack {
                        shape.stroke(rim.opacity(0.9), lineWidth: 5)
                        shape.stroke(band, lineWidth: 2.4)
                    }
                    .mask(rimMask)
                    .clipShape(shape)
                    shape.stroke(border, lineWidth: 2).clipShape(shape)
                }
                .overlay { if let tint { tint.blendMode(.color) } }
                .compositingGroup()
                .clipShape(shape)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: 深浅（1130 #6594–6605，照她点头的 /root/workroom/attachments/sugar-depth-1130k.jpg 一比一）
    // 第一排那套（顶上那道光、底下那条亮线、暗边）位置和形状一点不动，整套跟着身子一起变深：
    // 身子＝她选的色调压到这个深浅；原图比身子中段亮的地方＝高光，用身子色往白掺（#6603 别太淡；#6604 拉得很深时收一点，不然黑底上一道亮线）；
    // 比中段暗的地方按比例乘暗；外边框＝身子色深一档（#6599 高光、边框都要跟着深浅走，#6597 两头不许冒白光）
    private typealias RGB = (r: Double, g: Double, b: Double)
    private static func rgb(_ v: UInt32) -> RGB {
        (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
    private static func rgb(_ c: Color) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a) else { return (0.92, 0.92, 0.92) }
        return (min(1, max(0, Double(r))), min(1, max(0, Double(g))), min(1, max(0, Double(b))))
    }
    private static func lum(_ c: RGB) -> Double { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }
    private static func color(_ c: RGB) -> Color { Color(red: c.r, green: c.g, blue: c.b) }
    /// 换亮度、留色调（跟 blendMode(.color) 同一套算法：SetLum + ClipColor）
    private static func setLum(_ c: RGB, _ l: Double) -> RGB {
        let d = l - lum(c)
        var v = [c.r + d, c.g + d, c.b + d]
        let L = lum((v[0], v[1], v[2])), n = v.min()!, x = v.max()!
        if n < 0 { v = v.map { L + ($0 - L) * L / max(1e-6, L - n) } }
        if x > 1 { v = v.map { L + ($0 - L) * (1 - L) / max(1e-6, x - L) } }
        return (min(1, max(0, v[0])), min(1, max(0, v[1])), min(1, max(0, v[2])))
    }

    private static func deep(isUser: Bool, tint: Color?, depth: Double) -> (stops: [(CGFloat, Color)], border: Color) {
        let src = isUser ? her : him
        let mid = lum(rgb(src.min { abs($0.0 - 0.5) < abs($1.0 - 0.5) }!.1))   // 身子中段
        let base = tint.map { rgb($0) } ?? rgb(isUser ? 0xF4DAE8 : 0xEBEBEB)
        let body = setLum(base, mid * (1 - 0.9 * pow(depth, 1.5)))           // 开头走得慢：30 只浅浅压一档（#6601）
        // 高光往白掺多少：30 起 0.6，过一半越深越收；0～30 从原图的纯白慢慢过渡过来，刚拉的时候不跳
        let k = depth < 0.3 ? 1 - 0.4 * depth / 0.3 : 0.6 * (1 - 0.45 * pow(max(0, (depth - 0.5) / 0.5), 1.2))
        let hl: RGB = (body.r + (1 - body.r) * k, body.g + (1 - body.g) * k, body.b + (1 - body.b) * k)
        let stops = src.map { (f, v) -> (CGFloat, Color) in
            let l = lum(rgb(v))
            let a = min(1, max(0, (l - mid) / (1 - mid)))   // 比中段亮多少＝高光有多实
            let sh = min(1, l / mid)                        // 比中段暗多少＝乘暗多少
            return (f, color((body.r * sh * (1 - a) + hl.r * a, body.g * sh * (1 - a) + hl.g * a, body.b * sh * (1 - a) + hl.b * a)))
        }
        return (stops, color((body.r * 0.7, body.g * 0.7, body.b * 0.7)))
    }
}

/// 中间那块磨砂玻璃卡 / 底栏：1129 #6450 她：「语音气泡那样才是内框该有的样子」——不用系统材质（糊太狠、像实心），
/// 跟语音气泡同一套：聊天壁纸磨糊了按位置垫在后面（FrostedWallLens），再盖一层很薄的白。磨多糊设置里单独一根滑杆（SugarCardFog）。
/// 不投影子，边上一道细亮白线、外面一圈极淡的粉灰、里面一圈淡亮
struct SugarGlassCard: View {
    var radius: CGFloat = 30
    @AppStorage(SugarCardFog.dayKey) private var dayFog = SugarCardFog.standard
    @AppStorage(SugarCardFog.nightKey) private var nightFog = SugarCardFog.standard
    @AppStorage(AlcoveAppearance.themeKey) private var themeName = "haven"   // 按月亮时重画
    @Environment(\.chatWallpaperDescriptor) private var descriptor
    @Environment(\.chatWallpaperRaw) private var raw

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let _ = themeName
        let _ = AppDiag.count("玻璃卡重画")
        let night = AlcoveAppearance.isDark
        let fog = min(1, max(0, night ? nightFog : dayFog))
        // 1129 #6485 她：「选了内框全透应该是清晰的，但是还是模糊的」——里面拿没糊过的原图自己糊（不吃外面那层壁纸模糊），
        // 刻度从 0 起：最左＝不糊、不盖白；默认 0.235 ≈ 糊 11 点、白 0.13，跟原来那档一样
        // 1130 她截图：「夜晚的玻璃卡片没变色，还有一些地方有光边」→ #6514「不要遮罩，我说了不要白边」→ 她发回 1129 12:08 第一版预览
        //（外圈壁纸·内圈磨砂）「这是你之前做的」：黑夜照那版——磨砂跟白天一样（不额外盖黑），只留一根 1 点的淡白细线，
        // 后来加的那圈 1.5 点亮白边、里面那道白晕、外面那根粉线都不要
        FrostedWallLens(fog: fog, night: false,   // night 传 true 会盖黑（FrostTint 黑夜默认黑），她不要
                        radiusOverride: Int((fog * 47).rounded()), tintOverride: fog * 0.55)
            .environment(\.chatWallpaperDescriptor, raw ?? descriptor)
            .clipShape(shape)
            .overlay(shape.inset(by: 1.5).stroke(Color.white.opacity(night ? 0 : 0.22), lineWidth: 1))
            .overlay(shape.inset(by: 2).stroke(Color.white.opacity(night ? 0 : 0.35), lineWidth: 6).blur(radius: 5).clipShape(shape))
            .overlay(shape.strokeBorder(Color.white.opacity(night ? 0.45 : 0.88), lineWidth: night ? 1 : 1.5))
            .overlay(shape.stroke(Color(red: 150/255, green: 105/255, blue: 125/255, opacity: night ? 0 : 0.16), lineWidth: 1).padding(-0.5))
            .environment(\.colorScheme, night ? .dark : .light)
    }
}

/// 玻璃卡 / 底栏磨多糊（设置·外观，糖玻璃才有）。跟外面壁纸的模糊分开调（她 #6465「里面外面都要可以调节 分开调」）。
/// 0 ≈ 糊 3 点、1 ≈ 糊 37 点（FrostedWallLens 的刻度）；默认 0.235 ≈ 糊 11 点，就是她点头的预览那档
enum SugarCardFog {
    static let dayKey = "sugarCardFog"
    static let nightKey = "sugarCardFog.night"   // 1129 #6483 白天黑夜各一档
    static let standard = 0.235
    static func key(dark: Bool = AlcoveAppearance.isDark) -> String { dark ? nightKey : dayKey }
}

/// 时间那一行的字：1129 #6464 她：「数字改正常，英文圆润可爱一点」——Fredoka（静态 Medium，打包在 App 里，PostScript 名 Fredoka-Medium）
enum SugarStampFont {
    static let name = "Fredoka-Medium"
    static let size: CGFloat = 10.5
    static var font: Font { .custom(name, size: size) }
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
