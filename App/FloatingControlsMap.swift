import SwiftUI

/// A landscape device drawn like the player's own, with a 4:3 game and the
/// floating controls where they rest by default: the stats pill, the menu
/// button and the first quick action in one column beside the game, the
/// second quick action level with the first on the other side. The cutout
/// matches the device (camera on the left). Settings › Floating Button and
/// the welcome guide both draw it; the guide numbers the parts.
struct FloatingControlsMap: View {
    var showsMenuButton = true
    var opacity: Double = 1
    var actions: [QuickActionKind]
    var showsStats = false
    var numbered = false
    /// Changes when the positions are reset; only an identity for the view.
    var revision = 0
    /// The device to draw. Nil is this device, at its own screen shape; a
    /// gallery can force another one.
    var family: DeviceFamily?

    private static let accent = Color(FloatingButtonStyle.accent)

    var body: some View {
        let spec = DeviceSpec.spec(for: family ?? DeviceFamily.current, liveAspect: family == nil ? Self.liveAspect : nil)
        GeometryReader { proxy in
            let scale = proxy.size.width / spec.bodyWidth
            let plan = Plan(spec: spec, symbols: actions.prefix(QuickActionKind.limit).map(\.symbol),
                            showsStats: showsStats, showsMenuButton: showsMenuButton)
            ZStack(alignment: .topLeading) {
                bodyShell(spec, scale: scale)
                screen(spec, plan: plan, scale: scale)
                    .offset(x: spec.bx * scale, y: spec.by * scale)
            }
            .frame(width: spec.bodyWidth * scale, height: spec.bodyHeight * scale, alignment: .topLeading)
        }
        .aspectRatio(spec.bodyWidth / spec.bodyHeight, contentMode: .fit)
        .id(revision)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Floating Button"))
    }

    /// The long side over the short side of this device's screen.
    private static var liveAspect: CGFloat? {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        guard let bounds = scene?.screen.bounds, bounds.width > 0, bounds.height > 0 else { return nil }
        return max(bounds.width, bounds.height) / min(bounds.width, bounds.height)
    }

    // MARK: Body

    private func bodyShell(_ d: DeviceSpec, scale s: CGFloat) -> some View {
        let line = max(1, 2 * s)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: d.bodyR * s, style: .continuous)
                .fill(Color(hex: 0x1C1C1E))
                .overlay(
                    RoundedRectangle(cornerRadius: d.bodyR * s, style: .continuous)
                        .strokeBorder(Color(hex: 0x48484A), lineWidth: line)
                )
            switch d.cutout {
            case .none:
                // The Home button on the right, the speaker and camera on the left.
                let hx = d.W + d.bx * 1.5
                let cx = d.bx * 0.5
                let cy = d.by + d.H / 2
                Circle()
                    .strokeBorder(Color(hex: 0x5A5A5E), lineWidth: max(1, 2.5 * s))
                    .frame(width: 44 * s, height: 44 * s)
                    .offset(x: (hx - 22) * s, y: (cy - 22) * s)
                Circle()
                    .fill(Color(hex: 0x3A3A3C))
                    .frame(width: 8 * s, height: 8 * s)
                    .offset(x: (cx - 4) * s, y: (cy - 4) * s)
                RoundedRectangle(cornerRadius: 2 * s)
                    .fill(Color(hex: 0x3A3A3C))
                    .frame(width: 4 * s, height: 18 * s)
                    .offset(x: (cx - 2) * s, y: (cy - 30) * s)
            case .ipadCamera:
                Circle()
                    .fill(Color(hex: 0x3A3A3C))
                    .frame(width: 8 * s, height: 8 * s)
                    .offset(x: (d.bx + d.W / 2 - 4) * s, y: (d.by / 2 - 4) * s)
            default:
                EmptyView()
            }
        }
        .frame(width: d.bodyWidth * s, height: d.bodyHeight * s, alignment: .topLeading)
    }

    // MARK: Screen

    private func screen(_ d: DeviceSpec, plan: Plan, scale s: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color(hex: 0x050506)
            GameScene(scale: s)
                .frame(width: plan.game.width * s, height: plan.game.height * s)
                .offset(x: plan.game.minX * s, y: plan.game.minY * s)
            cutout(d, scale: s)
            if d.bottom > 0 {
                RoundedRectangle(cornerRadius: 3 * s)
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 140 * s, height: 5 * s)
                    .offset(x: (d.W / 2 - 70) * s, y: (d.H - 8 - 5) * s)
            }
            if let hud = plan.hud {
                statsPill(scale: s)
                    .frame(width: hud.width * s, height: hud.height * s)
                    .offset(x: hud.minX * s, y: hud.minY * s)
            }
            ForEach(plan.buttons) { button in
                glassButton(button, scale: s)
                    .opacity(opacity)
                    .offset(x: button.frame.minX * s, y: button.frame.minY * s)
            }
            if numbered {
                ForEach(plan.buttons) { button in
                    if let number = button.number {
                        badge(number)
                            .offset(x: button.frame.minX * s - 8, y: button.frame.minY * s - 8)
                    }
                }
                if let hud = plan.hud {
                    badge(3)
                        .offset(x: hud.minX * s - 6, y: hud.minY * s - 6)
                }
            }
        }
        .frame(width: d.W * s, height: d.H * s, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: d.r * s, style: .continuous))
    }

    @ViewBuilder
    private func cutout(_ d: DeviceSpec, scale s: CGFloat) -> some View {
        switch d.cutout {
        case .notch:
            // The notch hangs from the camera edge: rounded where it meets
            // the screen, with small curved shoulders where it leaves the frame.
            let top = d.H / 2 - d.cutHeight / 2
            let rr = d.cutRadius * 2.2
            let sh = d.cutRadius
            let cx = d.cutWidth * 0.42
            CornerShape(topLeading: 0, topTrailing: rr * s, bottomLeading: 0, bottomTrailing: rr * s)
                .fill(Color.black)
                .frame(width: d.cutWidth * s, height: d.cutHeight * s)
                .offset(x: 0, y: top * s)
            Shoulder(circleAtTop: true)
                .fill(Color.black, style: FillStyle(eoFill: true))
                .frame(width: sh * s, height: sh * s)
                .clipped()
                .offset(x: 0, y: (top - sh) * s)
            Shoulder(circleAtTop: false)
                .fill(Color.black, style: FillStyle(eoFill: true))
                .frame(width: sh * s, height: sh * s)
                .clipped()
                .offset(x: 0, y: (top + d.cutHeight) * s)
            RoundedRectangle(cornerRadius: 3 * s)
                .fill(Color(hex: 0x1A1A1C))
                .frame(width: 5 * s, height: 44 * s)
                .offset(x: (cx - 2.5) * s, y: (d.H / 2 - 22) * s)
            Circle()
                .fill(Color(hex: 0x15172A))
                .frame(width: 8 * s, height: 8 * s)
                .offset(x: (cx - 4) * s, y: (top + d.cutHeight * 0.22) * s)
        case .island:
            let ring = max(1, 1.5 * s)
            Capsule()
                .fill(Color.black)
                .background(Capsule().fill(Color.white.opacity(0.22)).padding(-ring))
                .frame(width: d.cutWidth * s, height: d.cutHeight * s)
                .offset(x: d.cutInset * s, y: (d.H / 2 - d.cutHeight / 2) * s)
        case .fold:
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 2 * s, height: d.H * s)
                .offset(x: (d.W / 2 - 1) * s, y: 0)
            Circle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 12 * s, height: 12 * s)
                .offset(x: (d.W * 0.75 - 6) * s, y: 14 * s)
        case .none, .ipadCamera:
            EmptyView()
        }
    }

    // MARK: Controls

    /// The folded stats HUD: a dot and the frame rate in a glass capsule.
    private func statsPill(scale s: CGFloat) -> some View {
        HStack(spacing: 6 * s) {
            Circle().fill(Color(hex: 0x34C759)).frame(width: 8 * s, height: 8 * s)
            Text(verbatim: "60")
                .font(.system(size: 15 * s, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.55), radius: 2 * s, x: 0, y: s)
        .padding(.horizontal, 10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(Color(red: 14 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.38)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: max(0.5, s)))
    }

    private func glassButton(_ button: Plan.Button, scale s: CGFloat) -> some View {
        let tint = button.isMenu
            ? Self.accent.opacity(0.7)
            : Color(red: 14 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.42)
        return Image(systemName: button.symbol)
            .font(.system(size: (button.isMenu ? 18 : 15) * s, weight: button.isMenu ? .medium : .semibold))
            .foregroundStyle(.white)
            .frame(width: button.frame.width * s, height: button.frame.height * s)
            .background(Circle().fill(.ultraThinMaterial))
            .background(Circle().fill(tint))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: max(0.5, s)))
            .shadow(color: .black.opacity(0.2), radius: 8 * s, x: 0, y: 4 * s)
    }

    private func badge(_ number: Int) -> some View {
        Text(verbatim: "\(number)")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 16, height: 16)
            .background(Circle().fill(Color(hex: 0xFFD60A)))
    }
}

// MARK: - Device specs

/// One device's shape, in landscape points with the camera on the left.
private struct DeviceSpec {
    enum Cutout { case none, notch, island, ipadCamera, fold }

    var W: CGFloat, H: CGFloat
    /// Screen corner radius.
    var r: CGFloat
    /// Bezel widths beside and above the screen.
    var bx: CGFloat, by: CGFloat
    var bodyR: CGFloat
    var cutout: Cutout
    var cutWidth: CGFloat = 0, cutHeight: CGFloat = 0, cutRadius: CGFloat = 0, cutInset: CGFloat = 0
    /// The safe inset on the camera side and the one under the home indicator.
    var safe: CGFloat
    var bottom: CGFloat

    var bodyWidth: CGFloat { W + 2 * bx }
    var bodyHeight: CGFloat { H + 2 * by }

    static func spec(for family: DeviceFamily, liveAspect: CGFloat?) -> DeviceSpec {
        var spec: DeviceSpec
        switch family {
        case .homeButton:
            spec = DeviceSpec(W: 667, H: 375, r: 0, bx: 66, by: 16, bodyR: 58, cutout: .none, safe: 0, bottom: 0)
        case .notch:
            spec = DeviceSpec(W: 844, H: 390, r: 47, bx: 12, by: 12, bodyR: 58, cutout: .notch,
                              cutWidth: 30, cutHeight: 209, cutRadius: 6, safe: 47, bottom: 21)
        case .notch13:
            spec = DeviceSpec(W: 844, H: 390, r: 47, bx: 12, by: 12, bodyR: 58, cutout: .notch,
                              cutWidth: 33, cutHeight: 162, cutRadius: 8, safe: 47, bottom: 21)
        case .island:
            spec = DeviceSpec(W: 852, H: 393, r: 55, bx: 11, by: 11, bodyR: 64, cutout: .island,
                              cutWidth: 37, cutHeight: 126, cutInset: 11, safe: 59, bottom: 21)
        case .island18:
            spec = DeviceSpec(W: 874, H: 402, r: 62, bx: 10, by: 10, bodyR: 70, cutout: .island,
                              cutWidth: 37, cutHeight: 82, cutInset: 11, safe: 62, bottom: 21)
        case .ipad:
            spec = DeviceSpec(W: 1180, H: 820, r: 18, bx: 26, by: 26, bodyR: 40, cutout: .ipadCamera, safe: 0, bottom: 20)
        case .fold:
            spec = DeviceSpec(W: 960, H: 680, r: 24, bx: 12, by: 12, bodyR: 34, cutout: .fold, safe: 0, bottom: 20)
        }
        if let liveAspect, liveAspect.isFinite, liveAspect > 1 {
            spec.W = (spec.H * liveAspect).rounded()
        }
        return spec
    }
}

// MARK: - Placement

/// Where everything rests in the preview, in the screen's own points; the
/// same rules as the app's FloatingColumns, and in the spots a 16:9 game gives
/// when a 4:3 one leaves room.
private struct Plan {
    struct Button: Identifiable {
        let id: String
        let symbol: String
        let isMenu: Bool
        let number: Int?
        let frame: CGRect
    }

    let game: CGRect
    let hud: CGRect?
    let buttons: [Button]

    init(spec d: DeviceSpec, symbols: [String], showsStats: Bool, showsMenuButton: Bool) {
        let W = d.W, H = d.H
        let gw = min(W, H * 4 / 3)
        let gh = gw / (4 / 3)
        let gx = (W - gw) / 2
        let gy = (H - gh) / 2
        game = CGRect(x: gx, y: gy, width: gw, height: gh)

        let safeL = d.safe, safeR = d.safe
        let leading = safeL
        let trailing = W
        let leftRoom = gx - leading
        let rightRoom = trailing - (gx + gw)
        let side = max(leftRoom, rightRoom)
        enum Dock { case floating, column, card, bar }
        var dock = Dock.floating
        if side >= 144 { dock = .card } else if side >= 68 { dock = .column } else if gy >= 64 { dock = .bar }

        let gw16 = min(W, H * 16 / 9)
        let gx16 = (W - gw16) / 2
        let ref = W - (gx16 + gw16) >= 44 + 16 ? (x: gx16, w: gw16) : (x: gx, w: gw)
        let colX = (ref.x + ref.w + W) / 2
        let aligned = (dock == .card || dock == .column) && W - (ref.x + ref.w) >= 44 + 16
        let topY: CGFloat = d.r > 30 ? 36 : 16

        var hudRect: CGRect?
        if showsStats {
            let w: CGFloat = 52, h: CGFloat = 32
            let x: CGFloat, y: CGFloat
            if aligned {
                x = colX - w / 2; y = topY
            } else if dock == .card || dock == .column {
                x = rightRoom >= leftRoom ? trailing - w : leading; y = 36
            } else if dock == .bar {
                x = safeL + 24; y = (gy - h) / 2
            } else {
                x = safeL + 12; y = 12
            }
            hudRect = CGRect(x: x, y: y, width: w, height: h)
        }
        hud = hudRect

        struct Entry {
            let id: String
            let size: CGFloat
            let symbol: String
            let isMenu: Bool
            let number: Int?
            let fx: CGFloat
            let fy: CGFloat
        }
        var entries: [Entry] = []
        if showsMenuButton {
            entries.append(Entry(id: "ball", size: 44, symbol: "moon.stars.fill", isMenu: true, number: 2, fx: 1, fy: 0))
        }
        if symbols.indices.contains(0) {
            entries.append(Entry(id: "qa0", size: 38, symbol: symbols[0], isMenu: false, number: 1, fx: 1, fy: 1))
        }
        if symbols.indices.contains(1) {
            entries.append(Entry(id: "qa1", size: 38, symbol: symbols[1], isMenu: false, number: nil, fx: 0, fy: 1))
        }

        let inset: CGFloat = 8
        let safeMinX = safeL + inset, safeMaxX = W - safeR - inset
        let safeMinY = inset, safeMaxY = H - d.bottom - inset
        var occupied: [CGRect] = hudRect.map { [$0.insetBy(dx: -8, dy: -8)] } ?? []
        func free(_ r: CGRect) -> Bool { !occupied.contains { $0.intersects(r) } }

        var placed: [Button] = []
        for e in entries {
            let half = e.size / 2
            let px0 = e.fx * W, py0 = e.fy * H
            // Bars run from the screen edge to the game, not from the safe edge.
            let bars = [(lo: CGFloat(0), hi: gx), (lo: gx + gw, hi: W)].filter { $0.hi - $0.lo >= e.size + 2 * inset }
            let bar = bars.first { $0.lo <= px0 && px0 <= $0.hi }
            let cx = bar.map { ($0.lo + $0.hi) / 2 } ?? (px0 < W / 2 ? safeMinX + half : safeMaxX - half)
            let cy = min(max(py0, safeMinY + half), safeMaxY - half)
            func at(_ y: CGFloat) -> CGRect { CGRect(x: cx - half, y: y - half, width: e.size, height: e.size) }
            var r = at(cy)
            if aligned {
                let leftX = ref.x >= e.size + 2 * inset ? ref.x / 2 : safeMinX + half
                let bottomY = safeMaxY - 19
                let ax = e.id == "qa1" ? leftX : colX
                // Without the pill the ball takes its place at the top.
                let ay = e.id == "ball" ? (hudRect.map { $0.maxY + 10 } ?? topY) + half : bottomY
                r = CGRect(x: ax - half, y: ay - half, width: e.size, height: e.size)
            } else if !free(r) {
                var off: CGFloat = 4
                var found: CGRect?
                while off < safeMaxY - safeMinY, found == nil {
                    for y in [cy + off, cy - off] where y >= safeMinY + half && y <= safeMaxY - half {
                        if free(at(y)) { found = at(y); break }
                    }
                    off += 4
                }
                if let found { r = found }
            }
            occupied.append(r.insetBy(dx: -4, dy: -4))
            placed.append(Button(id: e.id, symbol: e.symbol, isMenu: e.isMenu, number: e.number, frame: r))
        }
        buttons = placed
    }
}

// MARK: - Pieces

/// The visual-novel scene inside the 4:3 game: sky, moon, hills, a figure and
/// the text window. Everything is a fraction of the game, as in the design.
private struct GameScene: View {
    /// Points to pixels: the design's fixed sizes scale with the device.
    let scale: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            // The design's fixed sizes were given in the game's own points.
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: 0x8C96CC), location: 0),
                        .init(color: Color(hex: 0x5C6A9E), location: 0.48),
                        .init(color: Color(hex: 0x2B3050), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                Circle()
                    .fill(Color(hex: 0xF4F1E4))
                    .shadow(color: Color(hex: 0xF4F1E4).opacity(0.55), radius: w * 0.05)
                    .frame(width: w * 0.07, height: w * 0.07)
                    .offset(x: w * 0.76, y: h * 0.10)
                Ellipse().fill(Color(hex: 0x39406A))
                    .frame(width: w * 0.75, height: h * 0.70)
                    .offset(x: -w * 0.15, y: h * 0.52)
                Ellipse().fill(Color(hex: 0x2F3560))
                    .frame(width: w * 0.85, height: h * 0.70)
                    .offset(x: w * 0.35, y: h * 0.58)
                Circle().fill(Color(hex: 0x1C2140))
                    .frame(width: w * 0.11, height: w * 0.11)
                    .offset(x: w * 0.335, y: h * 0.26)
                CornerShape(topLeading: w * 0.20 * 0.45, topTrailing: w * 0.20 * 0.45,
                            bottomLeading: w * 0.20 * 0.08, bottomTrailing: w * 0.20 * 0.08)
                    .fill(Color(hex: 0x1C2140))
                    .frame(width: w * 0.20, height: h * 0.50)
                    .offset(x: w * 0.29, y: h * 0.40)
                // The text window, its name plate and two lines of text.
                RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                    .fill(Color(red: 10 / 255, green: 12 / 255, blue: 28 / 255).opacity(0.58))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: max(0.5, scale))
                    )
                    .frame(width: w * 0.92, height: h * 0.25)
                    .offset(x: w * 0.04, y: h * (1 - 0.04 - 0.25))
                RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                    .fill(Color(red: 94 / 255, green: 92 / 255, blue: 230 / 255).opacity(0.9))
                    .frame(width: w * 0.17, height: h * 0.07)
                    .offset(x: w * 0.07, y: h * (1 - 0.255 - 0.07))
                RoundedRectangle(cornerRadius: 3 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.78))
                    .frame(width: w * 0.66, height: h * 0.026)
                    .offset(x: w * 0.08, y: h * (1 - 0.17 - 0.026))
                RoundedRectangle(cornerRadius: 3 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.5))
                    .frame(width: w * 0.48, height: h * 0.026)
                    .offset(x: w * 0.08, y: h * (1 - 0.105 - 0.026))
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .clipped()
        }
    }
}

/// A rectangle with a radius of its own at each corner (iOS 16 has no
/// UnevenRoundedRectangle).
private struct CornerShape: Shape {
    var topLeading: CGFloat
    var topTrailing: CGFloat
    var bottomLeading: CGFloat
    var bottomTrailing: CGFloat

    func path(in rect: CGRect) -> Path {
        let tl = min(topLeading, min(rect.width, rect.height) / 2)
        let tr = min(topTrailing, min(rect.width, rect.height) / 2)
        let bl = min(bottomLeading, min(rect.width, rect.height) / 2)
        let br = min(bottomTrailing, min(rect.width, rect.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr,
                    startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br,
                    startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl,
                    startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl,
                    startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// The curved shoulder where a notch leaves the screen edge: a square that is
/// black except for a quarter circle centred on the corner beside the notch's
/// outer face (camera on the left).
private struct Shoulder: Shape {
    /// True for the one above the notch (its circle sits at the top right).
    var circleAtTop: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let center = CGPoint(x: rect.maxX, y: circleAtTop ? rect.minY : rect.maxY)
        path.addEllipse(in: CGRect(x: center.x - rect.width, y: center.y - rect.height,
                                   width: rect.width * 2, height: rect.height * 2))
        return path
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
