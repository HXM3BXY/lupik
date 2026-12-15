// ЛУПИК — оболочка приложения (окно с шайбой).
// Показывает страницу ui/index.html, по нажатию на шайбу запускает движок core.sh.
// Пароль устройства нужен один раз: при первом включении движок копируется в
// /usr/local/lupik (его владелец — система) и добавляется разрешение запускать
// именно этот один файл без пароля. Статус движка читаем из файла в /tmp.
// Кнопка обновления: скачивает новую версию с GitHub, пересобирает и перезапускает (Update-Lupik.sh).

import Cocoa
import WebKit
import UserNotifications

// Прозрачная полоса сверху окна: за неё можно таскать окно
// (сама веб-страница перетаскивать окно не умеет).
final class DragStrip: NSView {
    // Правый край (колокольчик, кнопки темы, звука и профиля) не перехватываем: пусть кнопки получают щелчки
    override func hitTest(_ point: NSPoint) -> NSView? {
        let free = 170.0 * frame.width / 440.0
        if point.x > frame.maxX - free { return nil }
        return super.hitTest(point)
    }
    override var mouseDownCanMoveWindow: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

// Значок в Dock с красным кружком и цифрой. Рисуем сами: системная наклейка у некоторых устройств не появляется.
final class BadgeTileView: NSView {
    var count: Int = 0 {
        didSet { needsDisplay = true }
    }
    // выбранная иконка: рисуем именно её, чтобы значок не слетал на стандартный
    var icon: NSImage? = nil {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shown: NSImage? = icon ?? NSApp.applicationIconImage
        if let img = shown {
            img.draw(in: bounds)
        }
        if count <= 0 { return }
        let text: String = count > 99 ? "99+" : String(count)
        let h: CGFloat = bounds.height * 0.36
        let font = NSFont.systemFont(ofSize: h * 0.66, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let label = text as NSString
        let sz = label.size(withAttributes: attrs)
        let w: CGFloat = max(h, sz.width + h * 0.55)
        let rect = NSRect(x: bounds.maxX - w - bounds.width * 0.02,
                          y: bounds.maxY - h - bounds.height * 0.02,
                          width: w, height: h)
        let path = NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2)
        NSColor(calibratedRed: 1.0, green: 0.23, blue: 0.19, alpha: 1.0).setFill()
        path.fill()
        path.lineWidth = h * 0.07
        NSColor(calibratedWhite: 1.0, alpha: 0.9).setStroke()
        path.stroke()
        label.draw(at: NSPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2), withAttributes: attrs)
    }
}

// MARK: - Touch Bar: цвет, флаг, плашки и слайдер

// Цвет в трёх числах: так проще смешивать оттенки без возни с цветовыми пространствами
struct TBRGB {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat

    init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }

    // из строки вида «#ff648c»; если не разобрали, берём фиолетовый
    init(hex: String) {
        var h = hex
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 6, let v = UInt32(h, radix: 16) {
            self.r = CGFloat((v >> 16) & 255) / 255.0
            self.g = CGFloat((v >> 8) & 255) / 255.0
            self.b = CGFloat(v & 255) / 255.0
        } else {
            self.r = 0.60
            self.g = 0.42
            self.b = 1.0
        }
    }

    static let violet = TBRGB(r: 0.60, g: 0.42, b: 1.0)
    static let white = TBRGB(r: 1.0, g: 1.0, b: 1.0)
    static let black = TBRGB(r: 0.0, g: 0.0, b: 0.0)

    func mixed(_ o: TBRGB, _ t: CGFloat) -> TBRGB {
        return TBRGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }
    func cg(_ a: CGFloat = 1.0) -> CGColor {
        return CGColor(red: r, green: g, blue: b, alpha: a)
    }
    func ns(_ a: CGFloat = 1.0) -> NSColor {
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }
}

// Флаг страны из двухбуквенного кода: FI -> 🇫🇮 (две «региональные буквы» подряд)
func tbFlagEmoji(_ code: String) -> String {
    var out = ""
    for u in code.uppercased().unicodeScalars {
        if u.value < 65 || u.value > 90 { return "" }
        if let f = UnicodeScalar(0x1F1E6 + (u.value - 65)) {
            out.unicodeScalars.append(f)
        } else {
            return ""
        }
    }
    return out.isEmpty ? "" : out
}

// Плашка на Touch Bar: две строки (мелкая подпись и основной текст), слева при желании значок-эмодзи
final class TBChipView: NSView {
    var icon: String = "" { didSet { refresh() } }
    var top: String = "" { didSet { refresh() } }
    var main: String = "" { didSet { refresh() } }
    var accent: TBRGB = TBRGB.violet { didSet { needsDisplay = true } }
    var minWidth: CGFloat = 70
    var maxWidth: CGFloat = 200

    private let topFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    private let mainFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private let iconFont = NSFont.systemFont(ofSize: 17)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func refresh() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func textWidth(_ s: String, _ f: NSFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: f]
        return ceil((s as NSString).size(withAttributes: attrs).width)
    }

    override var intrinsicContentSize: NSSize {
        var w = max(textWidth(top, topFont) + 2, textWidth(main, mainFont))
        w += 20
        if !icon.isEmpty { w += 24 }
        w = min(maxWidth, max(minWidth, w))
        return NSSize(width: w, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bg = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: 0.16, alpha: 1.0).setFill()
        bg.fill()
        accent.ns(0.5).setStroke()
        bg.lineWidth = 1.0
        bg.stroke()

        var x: CGFloat = 10
        if !icon.isEmpty {
            let ia: [NSAttributedString.Key: Any] = [.font: iconFont]
            let isz = (icon as NSString).size(withAttributes: ia)
            (icon as NSString).draw(at: NSPoint(x: x, y: (bounds.height - isz.height) / 2), withAttributes: ia)
            x += 24
        }
        let ps = NSMutableParagraphStyle()
        ps.lineBreakMode = .byTruncatingTail
        let ta: [NSAttributedString.Key: Any] = [
            .font: topFont,
            .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 1.0),
            .kern: 0.6,
            .paragraphStyle: ps
        ]
        let ma: [NSAttributedString.Key: Any] = [
            .font: mainFont,
            .foregroundColor: NSColor(calibratedWhite: 0.97, alpha: 1.0),
            .paragraphStyle: ps
        ]
        let avail = max(10, bounds.width - x - 9)
        let mh = ceil((main as NSString).size(withAttributes: ma).height)
        if top.isEmpty {
            let y = (bounds.height - mh) / 2
            (main as NSString).draw(in: NSRect(x: x, y: y, width: avail, height: mh), withAttributes: ma)
        } else {
            let th = ceil((top as NSString).size(withAttributes: ta).height)
            let total = mh + th - 1
            let y0 = (bounds.height - total) / 2
            (main as NSString).draw(in: NSRect(x: x, y: y0, width: avail, height: mh), withAttributes: ma)
            (top as NSString).draw(in: NSRect(x: x, y: y0 + mh - 1, width: avail, height: th), withAttributes: ta)
        }
    }
}

// Слайдер «вкинуть / сплюнуть лупик» для Touch Bar. Рисуем сами (слои Core Animation):
// цвет берётся у выбранной фракции, а включённые в приложении эффекты повторяются здесь.
final class TBSliderView: NSView {
    var onFire: (() -> Void)?
    private(set) var state = "off"

    private let H: CGFloat = 30
    private let knobD: CGFloat = 24
    private let inset: CGFloat = 3

    private var accent = TBRGB.violet
    private var fx: Set<String> = []
    private var progress: CGFloat = 0
    private var dragging = false
    private var fired = false
    private var grabDX: CGFloat = 0
    private var gen = 0
    private var builtW: CGFloat = 0

    private let clip = CALayer()
    private let track = CAGradientLayer()
    private let stripes = CAGradientLayer()
    private let fillL = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private let label = CATextLayer()
    private let arrows = CALayer()
    private var chevrons: [CAShapeLayer] = []
    private let knob = CAGradientLayer()
    private let bolt = CAShapeLayer()
    private let ringHost = CALayer()
    private let ring = CAShapeLayer()
    private let orbitHost = CALayer()
    private let orbitDot = CAShapeLayer()
    private let sparks = CAEmitterLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: 200, height: 30)
    }

    private var isOn: Bool {
        return state == "starting" || state == "running" || state == "warn"
    }
    private var travel: CGFloat {
        return max(1.0, bounds.width - knobD - inset * 2)
    }
    private func knobCenterX(_ p: CGFloat) -> CGFloat {
        return inset + knobD / 2 + p * travel
    }

    // MARK: сборка слоёв

    private func build() {
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = false

        clip.cornerRadius = H / 2
        clip.masksToBounds = true
        clip.borderWidth = 1.0
        root.addSublayer(clip)

        track.colors = [NSColor(calibratedWhite: 0.10, alpha: 1.0).cgColor, NSColor(calibratedWhite: 0.21, alpha: 1.0).cgColor]
        track.startPoint = CGPoint(x: 0.5, y: 1.0)
        track.endPoint = CGPoint(x: 0.5, y: 0.0)
        clip.addSublayer(track)

        stripes.startPoint = CGPoint(x: 0.0, y: 0.5)
        stripes.endPoint = CGPoint(x: 1.0, y: 0.5)
        stripes.opacity = 0
        clip.addSublayer(stripes)

        fillL.startPoint = CGPoint(x: 0.0, y: 0.5)
        fillL.endPoint = CGPoint(x: 1.0, y: 0.5)
        clip.addSublayer(fillL)

        sheen.startPoint = CGPoint(x: 0.0, y: 0.5)
        sheen.endPoint = CGPoint(x: 1.0, y: 0.5)
        sheen.colors = [NSColor.clear.cgColor, NSColor(calibratedWhite: 1.0, alpha: 0.38).cgColor, NSColor.clear.cgColor]
        sheen.locations = [0.0, 0.5, 1.0]
        sheen.opacity = 0
        clip.addSublayer(sheen)

        label.fontSize = 12
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.foregroundColor = NSColor(calibratedWhite: 1.0, alpha: 0.96).cgColor
        label.alignmentMode = .center
        label.truncationMode = .end
        label.contentsScale = 2.0
        label.shadowColor = NSColor.black.cgColor
        label.shadowOpacity = 0.55
        label.shadowRadius = 2.0
        label.shadowOffset = CGSize(width: 0, height: -0.5)
        label.string = ""
        clip.addSublayer(label)

        for i in 0..<3 {
            let c = CAShapeLayer()
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: 4, y: 4))
            p.addLine(to: CGPoint(x: 0, y: 8))
            c.path = p
            c.fillColor = nil
            c.strokeColor = NSColor(calibratedWhite: 1.0, alpha: 0.96).cgColor
            c.lineWidth = 1.8
            c.lineCap = .round
            c.lineJoin = .round
            c.frame = CGRect(x: CGFloat(i) * 7, y: 0, width: 5, height: 8)
            c.opacity = 0.3
            arrows.addSublayer(c)
            chevrons.append(c)
        }
        clip.addSublayer(arrows)

        // бегунок
        knob.bounds = CGRect(x: 0, y: 0, width: knobD, height: knobD)
        knob.cornerRadius = knobD / 2
        knob.type = .radial
        knob.startPoint = CGPoint(x: 0.35, y: 0.72)
        knob.endPoint = CGPoint(x: 1.0, y: 0.0)
        knob.shadowOffset = CGSize(width: 0, height: 0)
        knob.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: knobD, height: knobD), transform: nil)
        root.addSublayer(knob)

        // молния на бегунке
        let bp = CGMutablePath()
        bp.move(to: CGPoint(x: 14.2, y: 21.5))
        bp.addLine(to: CGPoint(x: 6.8, y: 12.2))
        bp.addLine(to: CGPoint(x: 11.2, y: 12.2))
        bp.addLine(to: CGPoint(x: 9.8, y: 2.8))
        bp.addLine(to: CGPoint(x: 17.4, y: 13.4))
        bp.addLine(to: CGPoint(x: 12.9, y: 13.4))
        bp.closeSubpath()
        bolt.frame = CGRect(x: 0, y: 0, width: knobD, height: knobD)
        bolt.path = bp
        bolt.lineJoin = .round
        knob.addSublayer(bolt)

        // бегущее кольцо вокруг бегунка
        ringHost.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        ringHost.position = CGPoint(x: knobD / 2, y: knobD / 2)
        ring.frame = ringHost.bounds
        ring.path = CGPath(ellipseIn: CGRect(x: 1.5, y: 1.5, width: 27, height: 27), transform: nil)
        ring.fillColor = nil
        ring.lineWidth = 1.6
        ring.lineDashPattern = [4, 4]
        ring.lineCap = .round
        ringHost.addSublayer(ring)
        knob.addSublayer(ringHost)

        // точка, бегущая по орбите
        orbitHost.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        orbitHost.position = CGPoint(x: knobD / 2, y: knobD / 2)
        orbitDot.frame = orbitHost.bounds
        orbitDot.path = CGPath(ellipseIn: CGRect(x: 26, y: 13, width: 3.6, height: 3.6), transform: nil)
        orbitHost.addSublayer(orbitDot)
        knob.addSublayer(orbitHost)

        // искры
        sparks.frame = CGRect(x: 0, y: 0, width: knobD, height: knobD)
        sparks.emitterPosition = CGPoint(x: knobD / 2, y: knobD / 2)
        sparks.emitterShape = .circle
        sparks.emitterSize = CGSize(width: 8, height: 8)
        sparks.renderMode = .additive
        sparks.birthRate = 0
        knob.addSublayer(sparks)

        // подвижное нажатие пальцем: если приходит как жест, а не как «мышь»
        let pan = NSPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = .direct
        addGestureRecognizer(pan)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            relayout(force: true)
            applyStyle()
        }
    }

    override func layout() {
        super.layout()
        relayout(force: false)
    }

    private func relayout(force: Bool) {
        let w = bounds.width
        if w < 20 { return }
        if !force && abs(w - builtW) < 0.5 { return }
        builtW = w
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = CGRect(x: 0, y: 0, width: w, height: H)
        track.frame = clip.bounds
        let p = w / 8.0
        stripes.frame = CGRect(x: 0, y: 0, width: w + p, height: H)
        sheen.frame = CGRect(x: -60, y: 0, width: 60, height: H)
        CATransaction.commit()
        placeKnob(progress, animated: false)
        layoutLabel()
    }

    // MARK: положение бегунка и подписи

    private func placeKnob(_ p: CGFloat, animated: Bool) {
        let cx = knobCenterX(p)
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.38)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }
        knob.position = CGPoint(x: cx, y: H / 2)
        let fw: CGFloat = p < 0.02 ? 0 : cx + 4
        fillL.frame = CGRect(x: 0, y: 0, width: fw, height: H)
        CATransaction.commit()
    }

    private var labelText: String {
        switch state {
        case "starting": return "Подключаю…"
        case "running": return "Сплюнуть лупик"
        case "warn": return "VPN пропал!"
        case "stopping": return "Отключаю…"
        case "error": return "Сбой. Вкинуть"
        default: return "Вкинуть лупик"
        }
    }

    private func layoutLabel() {
        let w = bounds.width
        let right = isOn
        let showArrows = (state == "off" || state == "running" || state == "error")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrows.isHidden = !showArrows
        arrows.transform = CATransform3DIdentity
        let aw: CGFloat = showArrows ? 26 : 0
        if right {
            arrows.frame = CGRect(x: 10, y: (H - 8) / 2, width: 19, height: 8)
            arrows.transform = CATransform3DMakeScale(-1, 1, 1)
            let lx = 10 + aw
            label.frame = CGRect(x: lx, y: (H - 16) / 2 + 0.5, width: max(10, w - knobD - inset * 2 - 6 - lx), height: 16)
        } else {
            arrows.frame = CGRect(x: w - 10 - 19, y: (H - 8) / 2, width: 19, height: 8)
            let lx = inset * 2 + knobD + 2
            label.frame = CGRect(x: lx, y: (H - 16) / 2 + 0.5, width: max(10, w - lx - 10 - aw), height: 16)
        }
        label.string = labelText
        CATransaction.commit()
    }

    private func goRest(animated: Bool) {
        progress = isOn ? 1.0 : 0.0
        placeKnob(progress, animated: animated)
        layoutLabel()
    }

    // MARK: состояние и оформление

    func setState(_ s: String) {
        state = s
        fired = false
        gen += 1
        applyStyle()
        if !dragging { goRest(animated: true) }
    }

    func setStyle(color: TBRGB, effects: Set<String>) {
        accent = color
        fx = effects
        applyStyle()
    }

    private func stripeColors(_ c: TBRGB) -> [Any] {
        var out: [Any] = []
        let clear = NSColor.clear.cgColor
        let tint = c.cg(0.20)
        for i in 0..<19 {
            if i % 2 == 0 { out.append(clear) } else { out.append(tint) }
        }
        return out
    }

    private func applyStyle() {
        let on = isOn
        var main = accent
        if state == "warn" { main = TBRGB(r: 1.0, g: 0.55, b: 0.24) }
        if state == "error" { main = TBRGB(r: 1.0, g: 0.35, b: 0.31) }
        let dark = main.mixed(TBRGB.black, 0.55)
        let light = main.mixed(TBRGB.white, 0.45)
        let gold = fx.contains("gold")
        let horizon = fx.contains("horizon")
        let goldMain = TBRGB(r: 0.96, g: 0.81, b: 0.35)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.borderColor = on ? main.cg(0.95) : TBRGB.white.cg(0.16)
        fillL.colors = [main.mixed(TBRGB.black, 0.62).cg(), main.mixed(TBRGB.black, 0.22).cg()]
        stripes.colors = stripeColors(light)
        stripes.opacity = fx.contains("bg") ? (on ? 0.9 : 0.45) : 0

        if gold {
            knob.colors = [TBRGB(r: 1.0, g: 0.96, b: 0.77).cg(), goldMain.cg(), TBRGB(r: 0.72, g: 0.53, b: 0.04).cg()]
            bolt.fillColor = TBRGB(r: 0.42, g: 0.28, b: 0.02).cg()
        } else if horizon {
            knob.colors = [TBRGB.black.cg(), main.mixed(TBRGB.black, 0.7).cg(), main.cg()]
            bolt.fillColor = TBRGB.white.cg()
        } else {
            knob.colors = [TBRGB.white.cg(), light.cg(), main.cg()]
            bolt.fillColor = main.mixed(TBRGB.black, 0.55).cg()
        }
        bolt.strokeColor = nil
        knob.shadowColor = (gold ? goldMain : main).cg()
        knob.shadowOpacity = on ? 0.9 : 0.5
        knob.shadowRadius = on ? 6 : 3

        ring.strokeColor = (gold ? goldMain : light).cg(0.95)
        ring.lineWidth = horizon ? 2.4 : 1.6
        if horizon {
            ring.lineDashPattern = nil
        } else {
            ring.lineDashPattern = [4, 4]
        }
        ringHost.isHidden = !(fx.contains("ring") || horizon)
        ringHost.opacity = on ? 1.0 : 0.55
        orbitDot.fillColor = light.cg()
        orbitHost.isHidden = !fx.contains("lid")
        CATransaction.commit()

        layoutLabel()
        setupSparks(light)
        restartAnimations()
    }

    private func dotImage() -> CGImage? {
        let s = 12
        guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return nil }
        let c = CGPoint(x: CGFloat(s) / 2, y: CGFloat(s) / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s) / 2, options: [])
        return ctx.makeImage()
    }

    private func setupSparks(_ c: TBRGB) {
        let cell = CAEmitterCell()
        cell.contents = dotImage()
        cell.birthRate = 9
        cell.lifetime = 0.9
        cell.velocity = 16
        cell.velocityRange = 8
        cell.emissionRange = CGFloat.pi * 2
        cell.scale = 0.55
        cell.scaleRange = 0.25
        cell.alphaSpeed = -1.0
        cell.color = c.cg()
        sparks.emitterCells = [cell]
        sparks.birthRate = (fx.contains("spark") && isOn) ? 1 : 0
    }

    // MARK: анимации

    private func restartAnimations() {
        knob.removeAnimation(forKey: "glow")
        knob.removeAnimation(forKey: "pulse")
        ringHost.removeAnimation(forKey: "rot")
        orbitHost.removeAnimation(forKey: "rot")
        stripes.removeAnimation(forKey: "drift")
        sheen.removeAnimation(forKey: "sweep")
        bolt.removeAnimation(forKey: "flick")
        for c in chevrons { c.removeAnimation(forKey: "wave") }

        let on = isOn
        let busy = (state == "starting" || state == "stopping" || state == "warn")
        let w = bounds.width

        if fx.contains("glow") {
            let a = CABasicAnimation(keyPath: "shadowRadius")
            a.fromValue = 3.0
            a.toValue = on ? 8.0 : 5.0
            a.duration = 0.9
            a.autoreverses = true
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            knob.add(a, forKey: "glow")
        }
        if busy {
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 1.0
            a.toValue = 1.13
            a.duration = state == "warn" ? 0.25 : 0.42
            a.autoreverses = true
            a.repeatCount = Float.infinity
            knob.add(a, forKey: "pulse")
        }
        if !ringHost.isHidden {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0.0
            a.toValue = Double.pi * 2
            a.duration = on ? 2.2 : 5.5
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            ringHost.add(a, forKey: "rot")
        }
        if !orbitHost.isHidden {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0.0
            a.toValue = -Double.pi * 2
            a.duration = on ? 1.5 : 3.2
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            orbitHost.add(a, forKey: "rot")
        }
        if fx.contains("bg") && w > 20 {
            let p = w / 8.0
            let x0 = (w + p) / 2
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = x0
            a.toValue = x0 - p
            a.duration = on ? 1.6 : 3.4
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            stripes.add(a, forKey: "drift")
        }
        if busy || fx.contains("holo") {
            sheen.opacity = 1
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -30.0
            a.toValue = Double(w + 30)
            a.duration = busy ? 1.0 : 2.6
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sheen.add(a, forKey: "sweep")
        } else {
            sheen.opacity = 0
        }
        if fx.contains("bolt") {
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [1.0, 1.0, 0.25, 1.0, 0.55, 1.0, 1.0]
            a.keyTimes = [0.0, 0.5, 0.54, 0.58, 0.62, 0.7, 1.0]
            a.duration = 1.7
            a.repeatCount = Float.infinity
            bolt.add(a, forKey: "flick")
        }
        if !arrows.isHidden {
            for (i, c) in chevrons.enumerated() {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.25
                a.toValue = 1.0
                a.duration = 0.5
                a.autoreverses = true
                a.repeatCount = Float.infinity
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.16
                a.fillMode = .backwards
                c.add(a, forKey: "wave")
            }
        }
    }

    // MARK: касание

    private func nudge() {
        let dir: CGFloat = isOn ? -1 : 1
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        a.fromValue = 0.0
        a.toValue = 7.0 * dir
        a.duration = 0.12
        a.autoreverses = true
        knob.add(a, forKey: "nudge")
    }

    private func begin(_ x: CGFloat) {
        if dragging || state == "stopping" { return }
        let cx = knobCenterX(progress)
        if abs(x - cx) > 42 {
            nudge()
            return
        }
        dragging = true
        fired = false
        grabDX = x - cx
        gen += 1
        arrows.opacity = 0
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func move(_ x: CGFloat) {
        if !dragging { return }
        var p = (x - grabDX - inset - knobD / 2) / travel
        p = min(1.0, max(0.0, p))
        progress = p
        placeKnob(p, animated: false)
        if !fired {
            if (!isOn && p >= 0.9) || (isOn && p <= 0.1) {
                fire()
            }
        }
    }

    private func fire() {
        fired = true
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        onFire?()
        let target: CGFloat = isOn ? 0.0 : 1.0
        progress = target
        placeKnob(target, animated: true)
    }

    private func end() {
        if !dragging { return }
        dragging = false
        arrows.opacity = 1
        gen += 1
        let g = gen
        if fired {
            // ждём, пока окно подтвердит новое состояние; не дождались: бегунок возвращается на место
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let s = self else { return }
                if s.gen == g {
                    s.fired = false
                    s.goRest(animated: true)
                }
            }
        } else {
            goRest(animated: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        begin(convert(event.locationInWindow, from: nil).x)
    }

    override func mouseDragged(with event: NSEvent) {
        move(convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        end()
    }

    @objc private func panned(_ g: NSPanGestureRecognizer) {
        let x = g.location(in: self).x
        switch g.state {
        case .began:
            begin(x)
            move(x)
        case .changed:
            move(x)
        case .ended, .cancelled, .failed:
            end()
        default:
            break
        }
    }
}

final class LupikApp: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKUIDelegate, UNUserNotificationCenterDelegate, NSTouchBarDelegate {

    private var window: NSWindow!
    private var web: WKWebView!
    private var timer: Timer?
    private var coreActive = false
    private var starting = false
    private var engine: Process?
    private var updating = false
    // красная цифра на значке в Dock: новая версия (1) + пропажи VPN, пока окно не смотрели
    private var badgeUpdate = false
    private var badgeAlerts = 0
    private var badgeNotes = 0          // непрочитанное в колокольчике и в чате (число приходит из окна)
    private var iconImage: NSImage? = nil
    private var badgeView: BadgeTileView? = nil
    // слайдер на Touch Bar
    private var tbSlider: TBSliderView? = nil
    private var tbExch: TBChipView? = nil
    private var tbCountry: TBChipView? = nil
    private var tbLevel: TBChipView? = nil
    private var tbState = "off"
    private var tbAccent = TBRGB.violet
    private var tbFx: Set<String> = []
    private var tbInfo: [String: Any] = [:]
    private let tbSliderId = NSTouchBarItem.Identifier("ru.lupik.connect")
    private let tbExchId = NSTouchBarItem.Identifier("ru.lupik.exchange")
    private let tbCountryId = NSTouchBarItem.Identifier("ru.lupik.country")
    private let tbLevelId = NSTouchBarItem.Identifier("ru.lupik.level")
    private var checking = false
    private var pollTicks = 0
    private var lastAutoCheck = Date.distantPast
    private var updTimer: Timer?
    private var checkTimer: Timer?
    private var updStarted = Date()
    private var quitForUpdate = false
    private var activity: NSObjectProtocol?
    private let pid = ProcessInfo.processInfo.processIdentifier

    private let installDir = "/usr/local/lupik"
    private var installedCore: String { return installDir + "/core.sh" }
    private var statusPath: String { return "/tmp/lupik-\(pid).status.json" }
    private var stopPath: String { return "/tmp/lupik-\(pid).stop" }
    private let updStatePath = "/tmp/lupik-update.state"
    private let updLogPath = "/tmp/lupik-update.log"

    // MARK: запуск приложения

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Запущено прямо из установочного окна (с диска, где нельзя ничего менять): просим сначала перетащить
        if Bundle.main.bundlePath.hasPrefix("/Volumes/") && !FileManager.default.isWritableFile(atPath: Bundle.main.bundlePath) {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Сначала перетащите ЛУПИК в «Программы»"
            a.informativeText = "Сейчас программа запущена прямо из установочного окна. Перетащите значок ЛУПИК на папку «Программы» рядом с ним, закройте окно и откройте ЛУПИК уже оттуда."
            a.addButton(withTitle: "Понятно")
            a.runModal()
            NSApp.terminate(nil)
            return
        }
        buildMenu()
        // Выбранная иконка возвращается сразу при запуске, не дожидаясь окна
        if let saved = UserDefaults.standard.string(forKey: "lupikIconName") {
            applyIcon(saved)
        } else {
            refreshBadge()
        }
        UNUserNotificationCenter.current().delegate = self
        // Разрешение на уведомления просим сразу при запуске, а не в тот момент, когда оно понадобится
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            self.logNotify(granted ? "разрешение есть" : "разрешения нет")
        }

        // Не даём устройству «усыплять» приложение, когда окно свёрнуто в Dock
        activity = ProcessInfo.processInfo.beginActivity(
            options: ProcessInfo.ActivityOptions.userInitiatedAllowingIdleSystemSleep,
            reason: "ЛУПИК следит за шлюзом")

        let conf = WKWebViewConfiguration()
        conf.userContentController.add(self, name: "lupik")
        conf.mediaTypesRequiringUserActionForPlayback = []   // сирена должна завестись сама, даже если в окно ещё не щёлкали
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 440, height: 720), configuration: conf)
        web.autoresizingMask = [.width, .height]
        web.uiDelegate = self

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 720))
        container.addSubview(web)
        let strip = DragStrip(frame: NSRect(x: 0, y: 720 - 44, width: 440, height: 44))
        strip.autoresizingMask = [.width, .minYMargin]
        container.addSubview(strip)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered,
                          defer: false)
        window.title = "ЛУПИК"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(calibratedRed: 0.035, green: 0.031, blue: 0.051, alpha: 1.0)
        window.contentView = container
        window.delegate = self

        // Размер можно менять, но пропорции окна сохраняются: страница сама подгоняет масштаб
        let size = window.frame.size
        window.aspectRatio = size
        window.minSize = NSSize(width: 330, height: (330.0 * size.height / size.width).rounded())
        window.center()
        // Запоминаем, где вы поставили окно и какого оно размера
        window.setFrameAutosaveName("LupikMainWindow")

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        setupTouchBar()

        if let res = Bundle.main.resourceURL {
            let dir = res.appendingPathComponent("ui")
            web.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }

        timer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(poll),
                                     userInfo: nil, repeats: true)

        // Раз в минуту тихо смотрим, не вышла ли новая версия (даже если окно спрятано)
        checkTimer = Timer.scheduledTimer(timeInterval: 60.0, target: self, selector: #selector(checkTick),
                                          userInfo: nil, repeats: true)
    }

    @objc private func checkTick() {
        autoCheckUpdate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // Красный крестик не закрывает ЛУПИК, а просто прячет окно, как в других программах
    // (в Dock остаётся обычный значок, шлюз продолжает работать). Жёлтая кнопка сворачивает окно как обычно.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    // Щелчок по значку в Dock возвращает окно
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    // Переключились на ЛУПИК (например, через Cmd+Tab) — тоже показываем спрятанное окно
    func applicationDidBecomeActive(_ notification: Notification) {
        // посмотрели окно: счётчик пропаж VPN обнуляется (цифра про новую версию остаётся, пока не обновитесь)
        badgeAlerts = 0
        refreshBadge()
        if let w = window, !w.isVisible, !w.isMiniaturized {
            w.makeKeyAndOrderFront(nil)
        }
        autoCheckUpdate()
    }

    // Красная цифра на значке в Dock
    // Цифра = столько же, сколько красных точек в самом приложении (колокольчик и чат) + пропажи VPN.
    // Плитку не убираем даже на нуле: если вернуть системную, Dock может показать стандартную иконку вместо выбранной.
    private func refreshBadge() {
        let total = max(badgeNotes, badgeUpdate ? 1 : 0) + badgeAlerts
        NSApp.dockTile.badgeLabel = nil
        if badgeView == nil {
            badgeView = BadgeTileView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        }
        if let img = iconImage { NSApp.applicationIconImage = img }
        badgeView?.icon = iconImage
        badgeView?.count = total
        NSApp.dockTile.contentView = badgeView
        NSApp.dockTile.display()
    }

    // Значок программы в Dock: картинки лежат в ui/icons, выбор приходит из окна («Меню → Значок»)
    private func applyIcon(_ name: String) {
        // в имени только маленькие латинские буквы и цифры: так нельзя подсунуть чужой путь
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        if name.isEmpty || name.count > 24 || name.rangeOfCharacter(from: allowed.inverted) != nil { return }
        guard let res = Bundle.main.resourcePath else { return }
        guard let img = NSImage(contentsOfFile: res + "/ui/icons/" + name + ".png") else { return }
        iconImage = img
        NSApp.applicationIconImage = img
        UserDefaults.standard.set(name, forKey: "lupikIconName")
        refreshBadge()
    }

    private func showMainWindow() {
        if let w = window {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        }
    }

    // При выходе просим движок выключиться и ждём, пока он вернёт настройки устройства
    func applicationWillTerminate(_ notification: Notification) {
        guard coreActive else { return }
        FileManager.default.createFile(atPath: stopPath, contents: Data())
        for _ in 0..<40 {
            if let d = FileManager.default.contents(atPath: statusPath),
               let s = String(data: d, encoding: .utf8),
               s.contains("\"state\":\"stopped\"") || s.contains("\"state\":\"error\"") {
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    // MARK: кнопка в окне

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else { return }
        if cmd == "start" {
            startCore()
        } else if cmd == "stop" {
            stopCore()
        } else if cmd == "hello" {
            sendHello()
        } else if cmd == "checkUpdate" {
            checkUpdate()
        } else if cmd == "applyUpdate" {
            applyUpdate()
        } else if cmd == "notify" {
            if (body["id"] as? String) == "vpnlost" {
                badgeAlerts += 1
                refreshBadge()
            }
            notify(title: (body["title"] as? String) ?? "ЛУПИК",
                   text: (body["body"] as? String) ?? "",
                   id: (body["id"] as? String) ?? "lupik",
                   reportDenied: false)
        } else if cmd == "setIcon" {
            if let name = body["id"] as? String { applyIcon(name) }
        } else if cmd == "badge" {
            if let n = body["n"] as? Int {
                badgeNotes = max(0, n)
                refreshBadge()
            }
        } else if cmd == "ui" {
            if let st = body["s"] as? String { tbSetState(st) }
        } else if cmd == "tb" {
            tbApply(body)
        } else if cmd == "copyLog" {
            copyLog()
        } else if cmd == "testNotify" {
            // на 10 секунд показываем цифру на значке: так можно проверить, что она рисуется
            badgeAlerts += 1
            refreshBadge()
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                self.badgeAlerts = max(0, self.badgeAlerts - 1)
                self.refreshBadge()
            }
            notify(title: "ЛУПИК",
                   text: "Уведомления работают. Так вы узнаете о новой версии и о пропавшем VPN.",
                   id: "lupik-test",
                   reportDenied: true)
        }
    }

    private func startCore() {
        if starting { return }
        if updating {
            js("window.lupik.onStartError('Идёт обновление ЛУПИК. Подождите, пока окно перезапустится')")
            return
        }
        try? FileManager.default.removeItem(atPath: stopPath)
        guard let core = Bundle.main.path(forResource: "core", ofType: "sh") else {
            js("window.lupik.onStartError('Не найден файл движка внутри приложения')")
            return
        }
        starting = true
        coreActive = true
        let startedAt = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            if self.helperReady(core) {
                // Движок уже установлен и разрешён: запускаем без пароля
                DispatchQueue.main.async {
                    self.starting = false
                    if let msg = self.launchViaSudo(startedAt: startedAt) {
                        self.coreActive = false
                        self.js("window.lupik.onStartError(" + self.jsQuote(msg) + ")")
                    }
                }
            } else {
                // Первый запуск (или движок обновился): один раз просим пароль
                let msg = self.installAndLaunch(core)
                DispatchQueue.main.async {
                    self.starting = false
                    if let m = msg {
                        self.coreActive = false
                        self.js("window.lupik.onStartError(" + self.jsQuote(m) + ")")
                    }
                }
            }
        }
    }

    private func stopCore() {
        FileManager.default.createFile(atPath: stopPath, contents: Data())
    }

    // MARK: запуск движка

    // Установлен ли такой же движок и разрешён ли его запуск без пароля
    private func helperReady(_ bundled: String) -> Bool {
        if !FileManager.default.contentsEqual(atPath: bundled, andPath: installedCore) { return false }
        return runQuiet("/usr/bin/sudo", ["-n", "-l", installedCore]) == 0
    }

    private func runQuiet(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    // Запуск без пароля. Возвращает текст ошибки или nil, если всё хорошо.
    private func launchViaSudo(startedAt: Date) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", installedCore, String(pid)]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let me = self else { return }
                me.engine = nil
                // Движок сразу завершился и ничего не написал: значит, не запустился
                if proc.terminationStatus != 0 && !me.statusWritten(since: startedAt) {
                    me.coreActive = false
                    me.js("window.lupik && window.lupik.onStartError("
                          + me.jsQuote("Не удалось запустить туннель. Нажмите на шайбу ещё раз") + ")")
                }
            }
        }
        do { try p.run() } catch { return "Не удалось запустить туннель" }
        engine = p
        return nil
    }

    private func statusWritten(since: Date) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: statusPath),
              let m = attrs[.modificationDate] as? Date else { return false }
        return m >= since.addingTimeInterval(-1)
    }

    // Один раз (с паролем): кладём движок в /usr/local/lupik, разрешаем запускать
    // только его без пароля и сразу запускаем. nil — успех, "cancel" — отмена пароля.
    private func installAndLaunch(_ core: String) -> String? {
        let user = NSUserName()
        var who = "%admin"
        if !user.isEmpty && user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil {
            who = user
        }
        let rule = who + " ALL=(root) NOPASSWD: " + installedCore
        let steps: [String] = [
            "/bin/mkdir -p " + installDir,
            "/usr/sbin/chown root:wheel " + installDir,
            "/bin/chmod 755 " + installDir,
            "/usr/bin/install -m 755 -o root -g wheel " + shellQuote(core) + " " + installedCore,
            "T=$(/usr/bin/mktemp /tmp/lupik-sudoers.XXXXXX)",
            "/bin/echo " + shellQuote(rule) + " > $T",
            "/usr/sbin/chown root:wheel $T",
            "/bin/chmod 440 $T",
            "/usr/sbin/visudo -c -f $T",
            "/bin/mkdir -p /etc/sudoers.d",
            "/bin/mv $T /etc/sudoers.d/lupik",
            "( /bin/bash " + installedCore + " " + String(pid) + " >/dev/null 2>&1 & )"
        ]
        let shellCmd = steps.joined(separator: " && ")
        let source = "do shell script \"" + appleScriptEscape(shellCmd) + "\" with administrator privileges"
        var err: NSDictionary?
        let script = NSAppleScript(source: source)
        _ = script?.executeAndReturnError(&err)
        if let e = err {
            let code = (e["NSAppleScriptErrorNumber"] as? Int) ?? 0
            if code == -128 { return "cancel" }
            return "Не удалось получить права администратора"
        }
        return nil
    }

    // MARK: обновление программы

    private var appVersion: String {
        return (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }
    private var appBuild: Int {
        return Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0") ?? 0
    }

    // Откуда брать обновления: файл update.conf внутри приложения (REPO=владелец/репозиторий)
    private func updateSource() -> (repo: String, branch: String)? {
        guard let path = Bundle.main.path(forResource: "update", ofType: "conf"),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var repo = ""
        var branch = "main"
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if key == "REPO" { repo = val } else if key == "BRANCH" { branch = val }
        }
        if repo.range(of: "^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", options: .regularExpression) == nil { return nil }
        if branch.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) == nil { return nil }
        return (repo, branch)
    }

    // Отправить в окно объект в виде JSON: window.lupik.<fn>({...})
    private func sendJSON(_ fn: String, _ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let str = String(data: d, encoding: .utf8) else { return }
        js("window.lupik && window.lupik." + fn + " && window.lupik." + fn + "(" + str + ")")
    }

    private func sendUpdateError(_ msg: String) {
        sendJSON("onUpdate", ["kind": "error", "msg": msg])
    }

    // Окно открылось: сообщаем версию и, если только что обновились, результат
    private func sendHello() {
        sendJSON("onVersion", ["version": appVersion, "build": appBuild, "configured": updateSource() != nil])
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: updStatePath),
              let m = attrs[.modificationDate] as? Date, Date().timeIntervalSince(m) < 180,
              let data = FileManager.default.contents(atPath: updStatePath),
              let text = String(data: data, encoding: .utf8) else { return }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line == "done" {
            sendJSON("onUpdate", ["kind": "done", "version": appVersion])
            try? FileManager.default.removeItem(atPath: updStatePath)
        } else if line.hasPrefix("fail:") {
            sendUpdateError(String(line.dropFirst(5)))
            try? FileManager.default.removeItem(atPath: updStatePath)
        }
    }

    // Тихая проверка: без окон и ошибок, только красная точка, если есть новая версия
    private func autoCheckUpdate() {
        if updating || checking { return }
        if Date().timeIntervalSince(lastAutoCheck) < 45 { return }
        lastAutoCheck = Date()
        checkUpdate(silent: true)
    }

    private func reportUpdateError(_ msg: String, _ silent: Bool) {
        sendJSON("onUpdate", ["kind": "error", "msg": msg, "silent": silent])
    }

    // Спрашиваем у GitHub, какая версия там лежит (маленький файл version.txt)
    private func checkUpdate(silent: Bool = false) {
        guard let src = updateSource() else {
            reportUpdateError("Обновления пока не настроены", silent)
            return
        }
        if checking || updating { return }
        let stamp = String(Int(Date().timeIntervalSince1970))
        guard let url = URL(string: "https://raw.githubusercontent.com/" + src.repo + "/" + src.branch + "/version.txt?t=" + stamp) else { return }
        checking = true
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 12)
        req.setValue("Lupik/" + appVersion, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, err in
            DispatchQueue.main.async {
                self.checking = false
                if err != nil {
                    self.reportUpdateError("Нет связи с GitHub. Проверьте интернет и VPN", silent)
                    return
                }
                guard let http = resp as? HTTPURLResponse else {
                    self.reportUpdateError("GitHub не ответил", silent)
                    return
                }
                if http.statusCode == 404 {
                    self.reportUpdateError("Не нашёл файл обновления на GitHub. Репозиторий должен быть публичным", silent)
                    return
                }
                if http.statusCode != 200 {
                    self.reportUpdateError("GitHub ответил ошибкой " + String(http.statusCode), silent)
                    return
                }
                let text = String(data: data ?? Data(), encoding: .utf8) ?? ""
                let first = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first.map { String($0) } ?? ""
                let parts = first.split(separator: " ").map { String($0) }
                if parts.count < 2 || Int(parts[1]) == nil
                    || parts[0].range(of: "^[0-9A-Za-z.]{1,12}$", options: .regularExpression) == nil {
                    self.reportUpdateError("Файл версии на GitHub прочитать не получилось", silent)
                    return
                }
                let build = Int(parts[1]) ?? 0
                let kind: String = (build > self.appBuild) ? "avail" : "none"
                let reply: [String: Any] = ["kind": kind, "version": parts[0], "build": build]
                self.sendJSON("onUpdate", reply)
                if kind == "avail" {
                    self.notifyNewVersion(parts[0], build)
                }
                // красная цифра на значке в Dock, если есть новая версия (видно и при скрытом окне)
                self.badgeUpdate = (kind == "avail")
                self.refreshBadge()
            }
        }.resume()
    }

    private func failUpdate(_ msg: String) {
        try? FileManager.default.removeItem(atPath: updStatePath)
        updating = false
        updTimer?.invalidate()
        updTimer = nil
        sendUpdateError(msg)
    }

    // Скачать новую версию и передать её скрипту Update-Lupik.sh
    private func applyUpdate() {
        if updating { return }
        if starting || coreActive {
            sendUpdateError("Сначала скиньте ЛУПИК, потом обновляйте")
            return
        }
        guard let src = updateSource() else {
            sendUpdateError("Обновления пока не настроены")
            return
        }
        guard let url = URL(string: "https://codeload.github.com/" + src.repo + "/zip/refs/heads/" + src.branch) else { return }
        updating = true
        sendJSON("onUpdate", ["kind": "progress", "text": "Скачиваю обновление…"])
        let currentBuild = appBuild
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        req.setValue("Lupik/" + appVersion, forHTTPHeaderField: "User-Agent")
        URLSession.shared.downloadTask(with: req) { tmp, resp, err in
            let fm = FileManager.default
            var problem: String? = nil
            var root = ""
            var work = ""
            if err != nil || tmp == nil {
                problem = "Не получилось скачать обновление. Проверьте интернет и VPN"
            } else if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                problem = "GitHub ответил ошибкой " + String(http.statusCode)
            } else {
                work = NSTemporaryDirectory() + "lupik-update-" + String(Int(Date().timeIntervalSince1970))
                let zipPath = work + "/u.zip"
                do {
                    try fm.createDirectory(atPath: work + "/src", withIntermediateDirectories: true, attributes: nil)
                    try fm.moveItem(atPath: tmp!.path, toPath: zipPath)
                } catch {
                    problem = "Не получилось сохранить скачанный файл"
                }
                if problem == nil {
                    let size = ((try? fm.attributesOfItem(atPath: zipPath))?[.size] as? NSNumber)?.intValue ?? 0
                    if size < 10_000 || size > 60_000_000 {
                        problem = "Скачанный архив выглядит неправильно"
                    }
                }
                if problem == nil && self.runQuiet("/usr/bin/ditto", ["-x", "-k", zipPath, work + "/src"]) != 0 {
                    problem = "Не получилось распаковать обновление"
                }
                if problem == nil {
                    let kids = (try? fm.contentsOfDirectory(atPath: work + "/src")) ?? []
                    let needed = ["main.swift", "core.sh", "Info.plist", "version.txt", "Update-Lupik.sh", "ui/index.html"]
                    let looksLikeRoot: (String) -> Bool = { path in
                        for f in needed {
                            if !fm.fileExists(atPath: path + "/" + f) { return false }
                        }
                        return true
                    }
                    // GitHub кладёт файлы в одну папку; если при загрузке на сайт случайно
                    // добавилась ещё одна вложенная папка, ищем и на уровень глубже
                    var candidates: [String] = []
                    for k in kids where !k.hasPrefix(".") && !k.hasPrefix("__") {
                        let p = work + "/src/" + k
                        candidates.append(p)
                        let subs = (try? fm.contentsOfDirectory(atPath: p)) ?? []
                        for j in subs where !j.hasPrefix(".") { candidates.append(p + "/" + j) }
                    }
                    for c in candidates where looksLikeRoot(c) { root = c; break }
                    if root.isEmpty { problem = "В скачанном архиве нет нужных файлов" }
                }
                if problem == nil {
                    let vt = (try? String(contentsOfFile: root + "/version.txt", encoding: .utf8)) ?? ""
                    let parts = vt.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" }).map { String($0) }
                    let newBuild = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
                    if newBuild <= currentBuild { problem = "Новой версии в скачанном архиве нет" }
                }
            }
            let finalProblem = problem
            let finalRoot = root
            let finalWork = work
            DispatchQueue.main.async {
                if let p = finalProblem {
                    if finalWork.contains("lupik-update-") { try? FileManager.default.removeItem(atPath: finalWork) }
                    self.failUpdate(p)
                    return
                }
                self.runUpdateScript(root: finalRoot, work: finalWork)
            }
        }.resume()
    }

    // Запускаем скрипт отдельно от приложения: он переживёт закрытие окна
    private func runUpdateScript(root: String, work: String) {
        try? FileManager.default.removeItem(atPath: updStatePath)
        let cmd = "/usr/bin/nohup /bin/bash " + shellQuote(root + "/Update-Lupik.sh")
            + " " + shellQuote(root) + " " + String(pid)
            + " " + shellQuote(Bundle.main.bundlePath) + " " + shellQuote(work)
            + " >" + shellQuote(updLogPath) + " 2>&1 </dev/null &"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            failUpdate("Не получилось запустить обновление")
            return
        }
        updStarted = Date()
        sendJSON("onUpdate", ["kind": "progress", "text": "Собираю новую версию. Это около минуты…"])
        updTimer = Timer.scheduledTimer(timeInterval: 1.0, target: self, selector: #selector(pollUpdate),
                                        userInfo: nil, repeats: true)
    }

    // Следим за ходом скрипта: build → install (тогда закрываемся сами) / fail
    @objc private func pollUpdate() {
        if Date().timeIntervalSince(updStarted) > 900 {
            failUpdate("Обновление зависло. Подробности: " + updLogPath)
            return
        }
        guard let data = FileManager.default.contents(atPath: updStatePath),
              let text = String(data: data, encoding: .utf8) else { return }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("fail:") {
            failUpdate(String(line.dropFirst(5)))
        } else if line == "install" && !quitForUpdate {
            quitForUpdate = true
            sendJSON("onUpdate", ["kind": "progress", "text": "Ставлю новую версию. Окно сейчас перезапустится…"])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
        }
    }

    // MARK: статус движка → окно

    @objc private func poll() {
        // тихая проверка обновлений: через несколько секунд после запуска и потом каждые 5 минут
        pollTicks += 1
        if pollTicks == 6 || pollTicks % 300 == 0 { autoCheckUpdate() }
        guard let data = FileManager.default.contents(atPath: statusPath),
              let s = String(data: data, encoding: .utf8) else { return }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return }
        if t.contains("\"state\":\"stopped\"") || t.contains("\"state\":\"error\"") {
            coreActive = false
        } else {
            coreActive = true
        }
        js("window.lupik && window.lupik.onStatus(" + t + ")")
    }

    private func js(_ code: String) {
        web.evaluateJavaScript(code, completionHandler: nil)
    }

    // MARK: уведомления устройства

    // Короткая запись в /tmp/lupik-notify.log: если пуш не пришёл, по ней видно, почему
    private func logNotify(_ text: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
        let path = "/tmp/lupik-notify.log"
        if let h = FileHandle(forWritingAtPath: path) {
            _ = h.seekToEndOfFile()
            h.write(line.data(using: .utf8) ?? Data())
            h.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // Запасной путь, если устройство не пускает уведомления от ЛУПИК: показываем через системную команду osascript
    private func fallbackNotify(title: String, text: String) {
        let script = "display notification \"" + appleScriptEscape(text) + "\" with title \"" + appleScriptEscape(title) + "\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        do {
            try p.run()
            logNotify("показал запасным путём: " + title)
        } catch {
            logNotify("запасной путь не сработал")
        }
    }

    // Показать уведомление в правом верхнем углу экрана. done(true) — уведомление точно показано
    private func notify(title: String, text: String, id: String, reportDenied: Bool, done: ((Bool) -> Void)? = nil) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            if !granted {
                self.logNotify("отказ в разрешении: " + title)
                self.fallbackNotify(title: title, text: text)
                DispatchQueue.main.async {
                    if reportDenied {
                        self.js("window.lupik && window.lupik.onNotifyDenied && window.lupik.onNotifyDenied()")
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                            _ = NSWorkspace.shared.open(u)
                        }
                    }
                    _ = NSApp.requestUserAttention(.informationalRequest)
                }
                done?(true)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text
            content.sound = UNNotificationSound.default
            let request = UNNotificationRequest(identifier: id + "-" + String(Int(Date().timeIntervalSince1970)), content: content, trigger: nil)
            center.add(request) { error in
                if error != nil {
                    self.logNotify("не удалось добавить: " + title)
                    self.fallbackNotify(title: title, text: text)
                } else {
                    self.logNotify("показал: " + title)
                }
                done?(true)
            }
        }
    }

    // О новой версии сообщаем сразу, а пока не обновились — напоминаем раз в сутки
    private func notifyNewVersion(_ version: String, _ build: Int) {
        let key = "lupikLastNotifiedBuild"
        let timeKey = "lupikLastNotifiedAt"
        let now = Date().timeIntervalSince1970
        let sameBuild = UserDefaults.standard.integer(forKey: key) >= build
        let last = UserDefaults.standard.double(forKey: timeKey)
        if sameBuild && now - last < 86400 { return }
        // подпрыгивающий значок в Dock заметен даже при выключенных уведомлениях
        _ = NSApp.requestUserAttention(.informationalRequest)
        notify(title: "Вышла новая версия ЛУПИК " + version,
               text: "Откройте ЛУПИК, нажмите на колокольчик и «Обновить».",
               id: "lupik-update",
               reportDenied: false,
               done: { ok in
                   if ok {
                       UserDefaults.standard.set(build, forKey: key)
                       UserDefaults.standard.set(now, forKey: timeKey)
                   }
               })
    }

    // Уведомление показываем, даже когда окно ЛУПИК открыто
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    // Окно «Выберите файлы» для кнопки «Добавить картинки фракций»
    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.begin { result in
            if result == .OK {
                completionHandler(panel.urls)
            } else {
                completionHandler(nil)
            }
        }
    }

    // Нажали на уведомление: показываем окно
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
        completionHandler()
    }

    // MARK: Touch Bar: слайдер «вкинуть / сплюнуть лупик» и плашки с обменом, страной и уровнем

    private func setupTouchBar() {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [tbSliderId, tbExchId, tbCountryId, tbLevelId]
        window.touchBar = bar
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == tbSliderId {
            logNotify("TouchBar: система запросила слайдер")
            let v = TBSliderView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
            v.onFire = { [weak self] in
                self?.tbToggle()
            }
            v.setStyle(color: tbAccent, effects: tbFx)
            v.setState(tbState)
            tbSlider = v
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            return item
        }
        if identifier == tbExchId {
            let v = TBChipView(frame: NSRect(x: 0, y: 0, width: 170, height: 30))
            v.maxWidth = 190
            tbExch = v
            tbRefreshChips()
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            return item
        }
        if identifier == tbCountryId {
            let v = TBChipView(frame: NSRect(x: 0, y: 0, width: 110, height: 30))
            v.maxWidth = 125
            tbCountry = v
            tbRefreshChips()
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            return item
        }
        if identifier == tbLevelId {
            let v = TBChipView(frame: NSRect(x: 0, y: 0, width: 80, height: 30))
            v.maxWidth = 100
            tbLevel = v
            tbRefreshChips()
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            return item
        }
        return nil
    }

    // Довели бегунок до края: делаем то же, что нажатие на шайбу в окне
    private func tbToggle() {
        logNotify("TouchBar: бегунок у края, состояние " + tbState + ", нажимаю шайбу")
        js("window.lupik && window.lupik.toggle && window.lupik.toggle()")
    }

    private func tbSetState(_ s: String) {
        tbState = s
        tbSlider?.setState(s)
    }

    // Из окна пришли цвет фракции, включённые эффекты, обмен, страна и уровень
    private func tbApply(_ body: [String: Any]) {
        tbInfo = body
        if let c = body["col"] as? String { tbAccent = TBRGB(hex: c) }
        let fxs = (body["fx"] as? String) ?? ""
        var set = Set<String>()
        for part in fxs.split(separator: ",") { set.insert(String(part)) }
        tbFx = set
        tbSlider?.setStyle(color: tbAccent, effects: tbFx)
        tbRefreshChips()
    }

    private func tbRefreshChips() {
        let fac = (tbInfo["fac"] as? String) ?? ""
        let lv = (tbInfo["lv"] as? NSNumber)?.intValue ?? 0
        let exw = (tbInfo["exw"] as? NSNumber)?.intValue ?? 0
        let ex = (tbInfo["ex"] as? String) ?? ""
        let cc = (tbInfo["cc"] as? String) ?? ""
        let cn = (tbInfo["cn"] as? String) ?? ""

        if let v = tbExch {
            v.accent = tbAccent
            if exw > 0 && !ex.isEmpty {
                v.top = "ОБМЕН · НЕДЕЛЯ " + String(exw)
                v.main = "★ " + ex
            } else {
                v.top = "ОБМЕН ЗНАЧКОВ"
                v.main = "неделя не выбрана"
            }
        }
        if let v = tbCountry {
            v.accent = tbAccent
            let flag = tbFlagEmoji(cc)
            v.icon = flag.isEmpty ? "🌐" : flag
            v.top = "СТРАНА VPN"
            v.main = cn.isEmpty ? "—" : cn
        }
        if let v = tbLevel {
            v.accent = tbAccent
            if fac.isEmpty {
                v.top = "ФРАКЦИЯ"
                v.main = "не выбрана"
            } else {
                v.top = fac.uppercased()
                v.main = "Ур. " + String(lv)
            }
        }
    }

    // MARK: отчёт для разбора неполадок

    // Копирует в буфер обмена свежий журнал: его можно вставить в чат, чтобы разобраться, что случилось
    private func copyLog() {
        func tail(_ path: String, _ n: Int) -> String {
            guard let d = FileManager.default.contents(atPath: path),
                  let t = String(data: d, encoding: .utf8) else { return "(пусто)" }
            let lines = t.components(separatedBy: "\n").filter { !$0.isEmpty }
            return lines.suffix(n).joined(separator: "\n")
        }
        var text = "ЛУПИК " + appVersion + " (сборка " + String(appBuild) + ")\n"
        text += "macOS " + ProcessInfo.processInfo.operatingSystemVersionString + "\n\n"
        text += "== журнал движка ==\n" + tail("/tmp/lupik.log", 200) + "\n\n"
        text += "== журнал уведомлений ==\n" + tail("/tmp/lupik-notify.log", 20) + "\n"
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        // последние строчки показываем и в чате поддержки
        sendJSON("onLog", ["text": tail("/tmp/lupik.log", 8)])
    }

    // MARK: мелочи

    private func shellQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func appleScriptEscape(_ s: String) -> String {
        return s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func jsQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "\\", with: "\\\\")
                      .replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    private func buildMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Спрятать окно",
                                   action: #selector(NSWindow.performClose(_:)),
                                   keyEquivalent: "w"))
        appMenu.addItem(NSMenuItem(title: "Свернуть",
                                   action: #selector(NSWindow.performMiniaturize(_:)),
                                   keyEquivalent: "m"))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(NSMenuItem(title: "Выйти из ЛУПИК",
                                   action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q"))
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }
}

let application = NSApplication.shared
let lupikDelegate = LupikApp()
application.delegate = lupikDelegate
application.setActivationPolicy(.regular)
application.run()
