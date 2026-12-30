// ЛУПИК — оболочка приложения (окно с шайбой).
// Показывает страницу ui/index.html, по нажатию на шайбу запускает движок core.sh.
// Пароль устройства нужен один раз: при первом включении движок копируется в
// /usr/local/lupik (его владелец — система) и добавляется разрешение запускать
// именно этот один файл без пароля. Статус движка читаем из файла в /tmp.
// Кнопка обновления: скачивает новую версию с GitHub, пересобирает и перезапускает (Update-Lupik.sh).

import Cocoa
import WebKit
import AVFoundation
import Speech
import UserNotifications

// Прозрачная полоса сверху окна: за неё можно таскать окно
// (сама веб-страница перетаскивать окно не умеет).
final class DragStrip: NSView {
    var holeA: CGFloat = 0
    var holeB: CGFloat = 0
    // Правый край (колокольчик, кнопки темы, звука и профиля) не перехватываем: пусть кнопки получают щелчки
    override func hitTest(_ point: NSPoint) -> NSView? {
        let free = 170.0 * frame.width / 440.0
        if point.x > frame.maxX - free { return nil }
        // Слева лежат кнопки окна, которые рисует страница: тоже не перехватываем
        let left = 66.0 * frame.width / 440.0
        if point.x < frame.minX + left { return nil }
        // Радио-остров лежит под полосой: страница сообщает, какой кусок сейчас занят им (доли ширины окна)
        if holeB > holeA && point.x >= frame.minX + holeA * frame.width && point.x <= frame.minX + holeB * frame.width { return nil }
        return super.hitTest(point)
    }
    override var mouseDownCanMoveWindow: Bool { return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

// Есть ли на этом устройстве Touch Bar: сначала смотрим на модель, потом на то, запущена ли служба панели
func deviceHasTouchBar() -> Bool {
    var size: Int = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var model = ""
    if size > 0 {
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        model = String(cString: buf)
    }
    let known: Set<String> = ["MacBookPro13,2", "MacBookPro13,3", "MacBookPro14,2", "MacBookPro14,3",
                              "MacBookPro15,1", "MacBookPro15,2", "MacBookPro15,3", "MacBookPro15,4",
                              "MacBookPro16,1", "MacBookPro16,2", "MacBookPro16,3", "MacBookPro16,4",
                              "MacBookPro17,1", "Mac14,7"]
    if known.contains(model) { return true }
    for app in NSWorkspace.shared.runningApplications {
        let id = app.bundleIdentifier ?? ""
        if id.hasPrefix("com.apple.touchbar") || id == "com.apple.controlstrip" { return true }
    }
    return false
}

// Слух кентов: распознаёт речь только на самом устройстве, без интернета. Звук не записывается в файл и никуда не отправляется,
// страница получает лишь готовые слова. Работает, пока страница просит (в звонке отряда с кентами и включённом микрофоне).
final class SpeechEar: NSObject {
    var onEvent: (([String: Any]) -> Void)?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()
    private var wanted = false
    private var running = false
    private var gen = 0
    private var restartWork: DispatchWorkItem?

    func setOn(_ on: Bool) {
        if on {
            if wanted { return }
            wanted = true
            begin()
        } else {
            if !wanted && !running { return }
            wanted = false
            teardown()
            emit(["state": "off"])
        }
    }

    private func emit(_ o: [String: Any]) {
        DispatchQueue.main.async { self.onEvent?(o) }
    }

    private func begin() {
        if running { return }
        let sp = SFSpeechRecognizer.authorizationStatus()
        if sp == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { _ in
                DispatchQueue.main.async { if self.wanted { self.begin() } }
            }
            return
        }
        if sp != .authorized {
            wanted = false
            emit(["state": "denied"])
            return
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { if self.wanted { self.begin() } }
            }
            return
        }
        if mic != .authorized {
            wanted = false
            emit(["state": "nomic"])
            return
        }
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU")), rec.isAvailable else {
            wanted = false
            emit(["state": "unavailable"])
            return
        }
        // только на устройстве: если системе нечем распознать русский без интернета, функцию не включаем
        if !rec.supportsOnDeviceRecognition {
            wanted = false
            emit(["state": "nodevice"])
            return
        }
        recognizer = rec
        startTask()
    }

    private func startTask() {
        guard wanted, let rec = recognizer else { return }
        gen += 1
        let myGen = gen
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        request = req
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        if fmt.sampleRate == 0 {
            wanted = false
            request = nil
            emit(["state": "nomic"])
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { buffer, _ in
            req.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            request = nil
            wanted = false
            emit(["state": "error"])
            return
        }
        running = true
        emit(["state": "on"])
        task = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self, self.gen == myGen else { return }
            if let r = result {
                self.emit(["text": r.bestTranscription.formattedString, "final": r.isFinal])
            }
            if error != nil || (result?.isFinal ?? false) {
                DispatchQueue.main.async { self.recycle(myGen) }
            }
        }
        // система сама обрывает слишком долгое распознавание: начинаем заново раз в 50 секунд
        restartWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.recycle(myGen) }
        restartWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 50, execute: w)
    }

    private func recycle(_ g: Int) {
        if g != gen { return }
        teardown()
        if wanted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if self.wanted && !self.running { self.startTask() }
            }
        }
    }

    private func teardown() {
        gen += 1
        restartWork?.cancel()
        restartWork = nil
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        running = false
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
        // Размеры и цвет сняты с системного значка из Dock: круг примерно 0,4 от плитки, без белой окантовки, цифра средней толщины.
        // Цвет задаём в sRGB: с «калиброванным» красным значок выходил бледным и оранжеватым.
        let text: String = count > 99 ? "99+" : String(count)
        let d: CGFloat = bounds.height * 0.40
        let font = NSFont.systemFont(ofSize: d * 0.52, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let label = text as NSString
        let sz = label.size(withAttributes: attrs)
        let w: CGFloat = text.count <= 2 ? d : max(d, sz.width + d * 0.62)
        // отступ от края плитки 3%: ничего не упирается в край и не обрезается
        let inset: CGFloat = bounds.width * 0.03
        let rect = NSRect(x: bounds.maxX - w - inset,
                          y: bounds.maxY - d - inset,
                          width: w, height: d)
        let path = NSBezierPath(roundedRect: rect, xRadius: d / 2, yRadius: d / 2)
        let top = NSColor(srgbRed: 236.0 / 255.0, green: 58.0 / 255.0, blue: 49.0 / 255.0, alpha: 1.0)
        let bottom = NSColor(srgbRed: 240.0 / 255.0, green: 72.0 / 255.0, blue: 66.0 / 255.0, alpha: 1.0)
        if let grad = NSGradient(starting: top, ending: bottom) {
            grad.draw(in: path, angle: -90)
        } else {
            top.setFill()
            path.fill()
        }
        // цифру ставим по высоте заглавных, а не по строке с запасом под хвостики: так она ровно по центру круга
        let origin = NSPoint(x: rect.midX - sz.width / 2,
                             y: rect.midY - font.capHeight / 2 + font.descender)
        label.draw(at: origin, withAttributes: attrs)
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

    var lum: CGFloat { return 0.30 * r + 0.59 * g + 0.11 * b }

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

// Цвета крышки шайбы (вкус): светлый центр, середина, тёмный край и ободок
struct TBLid {
    var a: TBRGB
    var m: TBRGB
    var b: TBRGB
    var rim: TBRGB
    static let violet = TBLid(a: TBRGB(hex: "#8e63d6"), m: TBRGB(hex: "#6c44b5"), b: TBRGB(hex: "#4a2494"), rim: TBRGB(hex: "#6a3fb0"))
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
    return out
}

// Кольцо из картинки: цвет и прозрачность зависят от угла (по часовой стрелке от верха, 0...1).
// inner и outer: доли радиуса картинки (1 = край).
func tbRingImage(px: Int, inner: CGFloat, outer: CGFloat,
                 colorAt: (CGFloat) -> (CGFloat, CGFloat, CGFloat, CGFloat)) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let raw = ctx.data else { return nil }
    let p = raw.assumingMemoryBound(to: UInt8.self)
    let bpr = ctx.bytesPerRow
    let c = CGFloat(px) / 2.0
    let edge = 1.0 / c
    for y in 0..<px {
        for x in 0..<px {
            let dx = CGFloat(x) + 0.5 - c
            let dy = CGFloat(y) + 0.5 - c
            let r = sqrt(dx * dx + dy * dy) / c
            let a1 = min(1.0, max(0.0, (r - inner) / edge + 0.5))
            let a2 = min(1.0, max(0.0, (outer - r) / edge + 0.5))
            let cover = a1 * a2
            if cover <= 0.001 { continue }
            var f = atan2(dx, -dy) / (2.0 * CGFloat.pi)
            if f < 0 { f += 1.0 }
            let col = colorAt(f)
            let al = min(1.0, max(0.0, col.3 * cover))
            let o = y * bpr + x * 4
            p[o] = UInt8(min(255.0, max(0.0, col.0 * al * 255.0)))
            p[o + 1] = UInt8(min(255.0, max(0.0, col.1 * al * 255.0)))
            p[o + 2] = UInt8(min(255.0, max(0.0, col.2 * al * 255.0)))
            p[o + 3] = UInt8(min(255.0, max(0.0, al * 255.0)))
        }
    }
    return ctx.makeImage()
}

// Кольцо фракции: как в приложении, прозрачное до 40 % оборота, дальше разгорается
func tbCometImage(_ c: TBRGB, inner: CGFloat, outer: CGFloat) -> CGImage? {
    return tbRingImage(px: 128, inner: inner, outer: outer) { f in
        if f <= 0.4 { return (c.r, c.g, c.b, 0.0) }
        return (c.r, c.g, c.b, (f - 0.4) / 0.6)
    }
}

// Золотая аура: те же цвета, что в приложении (#f4cf5a, #fff6c2, #c99a22 по кругу)
func tbGoldImage(inner: CGFloat, outer: CGFloat) -> CGImage? {
    let g1: (CGFloat, CGFloat, CGFloat) = (0.957, 0.812, 0.353)
    let g2: (CGFloat, CGFloat, CGFloat) = (1.0, 0.965, 0.761)
    let g3: (CGFloat, CGFloat, CGFloat) = (0.788, 0.604, 0.133)
    let stops: [(CGFloat, CGFloat, CGFloat)] = [g1, g2, g3, g1, g2, g3, g1]
    return tbRingImage(px: 128, inner: inner, outer: outer) { f in
        let x = f * 6.0
        var i = Int(x)
        if i > 5 { i = 5 }
        let t = x - CGFloat(i)
        let a = stops[i]
        let b = stops[i + 1]
        return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t, 1.0)
    }
}

// Плитка с молниями фракции для узора на фоне полосы (как фон главного экрана)
func tbBoltTile(_ c: TBRGB) -> NSImage {
    let size: CGFloat = 30
    let s: CGFloat = size / 96.0
    return NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
        let pts: [(CGFloat, CGFloat)] = [(15.5, 1), (3, 19), (10.5, 19), (8, 33), (21, 13), (13, 13)]
        func bolt(_ tx: CGFloat, _ ty: CGFloat, _ deg: CGFloat) {
            let a = deg * CGFloat.pi / 180.0
            let ca = cos(a)
            let sa = sin(a)
            let path = NSBezierPath()
            for (i, q) in pts.enumerated() {
                let dx = q.0 - 12.0
                let dy = q.1 - 17.0
                let rx = 12.0 + dx * ca - dy * sa
                let ry = 17.0 + dx * sa + dy * ca
                let pt = NSPoint(x: (tx + 1.1 * rx) * s, y: (ty + 1.1 * ry) * s)
                if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
            }
            path.close()
            path.fill()
        }
        c.ns(0.9).setFill()
        bolt(14, 8, -12)
        bolt(58, 54, 10)
        return true
    }
}

// Плашка на Touch Bar: две строки (мелкая подпись и основной текст), слева при желании флаг или аватар
final class TBChipView: NSView {
    var kind: String = ""
    var icon: String = "" { didSet { refresh() } }
    var avatar: Bool = false { didSet { refresh() } }
    var top: String = "" { didSet { refresh() } }
    var main: String = "" { didSet { refresh() } }
    var accent: TBRGB = TBRGB.violet { didSet { needsDisplay = true } }
    var minWidth: CGFloat = 70
    var maxWidth: CGFloat = 200
    var onTap: (() -> Void)?

    private var pressed = false
    private var lastTap = Date.distantPast
    private let topFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    private let mainFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private let iconFont = NSFont.systemFont(ofSize: 17)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.allowedTouchTypes = .direct
        addGestureRecognizer(click)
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
        if avatar { w += 25 }
        w = min(maxWidth, max(minWidth, w))
        return NSSize(width: w, height: 30)
    }

    private func fireTap() {
        if onTap == nil { return }
        if Date().timeIntervalSince(lastTap) < 0.4 { return }
        lastTap = Date()
        onTap?()
    }

    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        fireTap()
    }

    override func mouseDown(with event: NSEvent) {
        if onTap != nil {
            pressed = true
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if pressed {
            pressed = false
            needsDisplay = true
            fireTap()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bg = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        NSColor(calibratedWhite: pressed ? 0.26 : 0.16, alpha: 1.0).setFill()
        bg.fill()
        accent.ns(0.5).setStroke()
        bg.lineWidth = 1.0
        bg.stroke()

        var x: CGFloat = 10
        if avatar {
            let ar = NSRect(x: 6, y: 4, width: 22, height: 22)
            let circle = NSBezierPath(ovalIn: ar)
            accent.ns(1.0).setFill()
            circle.fill()
            NSGraphicsContext.saveGraphicsState()
            circle.addClip()
            accent.mixed(TBRGB.black, 0.6).ns(1.0).setFill()
            NSBezierPath(ovalIn: NSRect(x: ar.midX - 3.6, y: ar.midY + 0.2, width: 7.2, height: 7.2)).fill()
            NSBezierPath(ovalIn: NSRect(x: ar.midX - 8.5, y: ar.minY - 8.5, width: 17, height: 15)).fill()
            NSGraphicsContext.restoreGraphicsState()
            x = 35
        }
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

// Тревога на Touch Bar: пропал VPN, и на всю панель поверх всех кнопок идёт плашка в стиле выбранной сирены:
// 1 — красная мигающая надпись; 2 — бегущая строка и «звуковая дорожка» (столбики); 3 — дикий монтаж со вспышками.
// Всё рисует сама программа.
final class TBAlertView: NSView {
    var onTap: (() -> Void)?
    let widthPt: CGFloat = 670

    private let messageLong = "ВАС ЗАДУДОСИЛ   •   ТОНИ ГОВНЯНО   •   ПЕРЕПОДКЛЮЧИТЕ VPN"
    private let messageShort = "ВАС ЗАДУДОСИЛ"
    private let wildWords = ["ВАС", "ЗА", "ДУ", "ДО", "СИЛ", "ТОНИ", "ГОВ", "НЯ", "НО", "ПЕРЕ", "ПОД", "КЛЮ", "ЧИ", "ТЕ", "VPN", "ВАС ЗАДУДОСИЛ", "ТОНИ ГОВНЯНО"]
    private let wildBG: [(CGFloat, CGFloat, CGFloat)] = [(0.0, 0.0, 0.0), (1.0, 1.0, 1.0), (0.83, 0.16, 0.11), (0.04, 0.18, 0.35), (0.17, 0.10, 0.54), (0.30, 0.30, 0.30)]
    private let glow = CALayer()
    private let bars = CALayer()
    private let strip = CALayer()
    private let textA = CATextLayer()
    private let textB = CATextLayer()
    private var barLayers: [CALayer] = []
    private var lastTap = Date.distantPast
    private var builtW: CGFloat = -1
    private var style = 1
    private var wildTimer: Timer?
    private var wildTick = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.16, green: 0.02, blue: 0.02, alpha: 1.0).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedRed: 1.0, green: 0.35, blue: 0.3, alpha: 1.0).cgColor
        glow.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.2, blue: 0.17, alpha: 1.0).cgColor
        layer?.addSublayer(glow)
        layer?.addSublayer(bars)
        let sc = NSScreen.main?.backingScaleFactor ?? 2.0
        textA.contentsScale = sc
        textB.contentsScale = sc
        textA.isWrapped = false
        textB.isWrapped = false
        textA.foregroundColor = NSColor.white.cgColor
        textB.foregroundColor = NSColor.white.cgColor
        strip.addSublayer(textA)
        strip.addSublayer(textB)
        layer?.addSublayer(strip)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.allowedTouchTypes = .direct
        addGestureRecognizer(click)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: widthPt, height: 30)
    }

    // Какая сирена выбрана: 1, 2 или 3
    func setStyle(_ s: Int) {
        let n = (s == 2 || s == 3) ? s : 1
        if n == style && builtW >= 0 { return }
        style = n
        rebuild()
    }

    override func layout() {
        super.layout()
        if abs(builtW - bounds.width) > 0.4 { rebuild() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuild() } else { stopWild() }
    }

    private func stopWild() {
        wildTimer?.invalidate()
        wildTimer = nil
    }

    // Один «кадр» дикого монтажа: новый цвет фона, новое слово, новый размер и сдвиг
    private func wildStep() {
        wildTick += 1
        let k = wildTick
        let bg = wildBG[(k * 5 + k / 3) % wildBG.count]
        let word = wildWords[(k * 7 + k / 5) % wildWords.count]
        let dark = (bg.0 + bg.1 + bg.2) < 1.2
        let fg = dark ? NSColor.white : NSColor.black
        let size = CGFloat(18 + (k % 4) * 4)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .heavy),
            .foregroundColor: fg
        ]
        let attr = NSAttributedString(string: word, attributes: attrs)
        let tw = ceil(attr.size().width)
        let th = ceil(attr.size().height)
        let jx = CGFloat((k * 31) % 17) - 8
        let jy = CGFloat((k * 17) % 5) - 2
        let x = max(2, min(bounds.width - tw - 2, (bounds.width - tw) / 2 + jx * 8))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.backgroundColor = NSColor(calibratedRed: bg.0, green: bg.1, blue: bg.2, alpha: 1.0).cgColor
        textA.string = attr
        textA.frame = CGRect(x: x, y: floor((30 - th) / 2) + jy, width: tw, height: th)
        CATransaction.commit()
    }

    // Раскладываем всё заново под выбранную сирену
    private func rebuild() {
        let avail = bounds.width
        if avail < 40 { return }
        builtW = avail
        stopWild()
        strip.removeAllAnimations()
        glow.removeAllAnimations()
        for l in barLayers { l.removeFromSuperlayer() }
        barLayers.removeAll()
        let msg = (style == 1) ? messageShort : messageLong
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 19, weight: .heavy),
            .foregroundColor: NSColor.white
        ]
        let attr = NSAttributedString(string: msg, attributes: attrs)
        let tw = ceil(attr.size().width)
        let th = ceil(attr.size().height)
        let ty = floor((30 - th) / 2)
        let fits = (style == 3) || (tw + 28 <= avail)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = bounds
        glow.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.2, blue: 0.17, alpha: 1.0).cgColor
        glow.opacity = (style == 2) ? 0.3 : 1.0
        bars.frame = bounds
        bars.isHidden = (style != 2)
        textA.string = attr
        textB.string = attr
        if fits {
            // влезает: стоит по центру
            strip.frame = CGRect(x: 0, y: 0, width: avail, height: 30)
            textA.frame = CGRect(x: (avail - tw) / 2, y: ty, width: tw, height: th)
            textB.isHidden = true
        } else {
            // не влезает: две копии идут друг за другом, строка бежит влево и бесшовно начинается заново
            let gap: CGFloat = 70
            strip.frame = CGRect(x: 0, y: 0, width: tw * 2 + gap, height: 30)
            textA.frame = CGRect(x: 0, y: ty, width: tw, height: th)
            textB.frame = CGRect(x: tw + gap, y: ty, width: tw, height: th)
            textB.isHidden = false
        }
        CATransaction.commit()
        if !fits {
            let gap: CGFloat = 70
            let dist = Double(tw + gap)
            let a = CABasicAnimation(keyPath: "transform.translation.x")
            a.fromValue = NSNumber(value: 0.0)
            a.toValue = NSNumber(value: -dist)
            a.duration = dist / 95.0
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            a.repeatCount = Float.infinity
            a.isRemovedOnCompletion = false
            strip.add(a, forKey: "marquee")
        }
        if style == 1 {
            // красная плашка мигает
            let blink = CABasicAnimation(keyPath: "opacity")
            blink.fromValue = NSNumber(value: 1.0)
            blink.toValue = NSNumber(value: 0.2)
            blink.duration = 0.45
            blink.autoreverses = true
            blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blink.repeatCount = Float.infinity
            blink.isRemovedOnCompletion = false
            glow.add(blink, forKey: "blink")
        } else if style == 2 {
            // «звуковая дорожка»: столбики разной высоты бегают вверх-вниз под бегущей строкой
            let n = max(8, Int(avail / 9))
            let step = avail / CGFloat(n)
            for i in 0..<n {
                let b = CALayer()
                b.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.5, alpha: 0.55).cgColor
                b.anchorPoint = CGPoint(x: 0.5, y: 0.0)
                b.bounds = CGRect(x: 0, y: 0, width: 5, height: 26)
                b.position = CGPoint(x: step * (CGFloat(i) + 0.5), y: 2)
                bars.addSublayer(b)
                barLayers.append(b)
                let h = CABasicAnimation(keyPath: "transform.scale.y")
                h.fromValue = NSNumber(value: 0.12)
                h.toValue = NSNumber(value: 1.0)
                h.duration = 0.18 + Double((i * 37) % 11) * 0.045
                h.autoreverses = true
                h.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                h.repeatCount = Float.infinity
                h.isRemovedOnCompletion = false
                b.add(h, forKey: "eq")
            }
        } else {
            // дикий монтаж: быстрая смена цветов и слов (если в системе включено «уменьшить движение» — заметно реже)
            let slow = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let t = Timer(timeInterval: slow ? 0.6 : 0.09, repeats: true) { [weak self] tm in
                if let me = self { me.wildStep() } else { tm.invalidate() }
            }
            RunLoop.main.add(t, forMode: .common)
            wildTimer = t
            wildStep()
        }
    }

    private func fireTap() {
        if onTap == nil { return }
        if Date().timeIntervalSince(lastTap) < 0.4 { return }
        lastTap = Date()
        onTap?()
    }

    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        fireTap()
    }

    override func mouseUp(with event: NSEvent) {
        fireTap()
    }
}

// Плашка профиля на Touch Bar: аватарка, ник, уровень, полоска вкидов и эффекты.
// Всё рисует окно приложения (так плашка выглядит так же, как в профиле), а сюда приходит лента кадров одной картинкой.
final class TBPlateView: NSView {
    var onTap: (() -> Void)?
    // Если задано, плашка сообщает, в какой её части нажали (доля ширины от 0 до 1): так у плашки радио есть кнопки
    var onTapAt: ((CGFloat) -> Void)?
    var plateId: String = ""
    var placeholder: String = "" { didSet { ph.string = placeholder } }
    var widthPt: CGFloat = 130 {
        didSet { if abs(oldValue - widthPt) > 0.4 { invalidateIntrinsicContentSize() } }
    }

    private let host = CALayer()
    private let ph = CATextLayer()
    private let textClip = CALayer()
    private let textL = CALayer()
    private let fade = CAGradientLayer()
    private var frames: [CGImage] = []
    private var period: Double = 2.0
    private var pressed = false
    private var lastTap = Date.distantPast
    private var scrollDist: CGFloat = 0
    // Если окно прислало порядок кадров (seq), ролик идёт по часам: кадры повторяются по списку с одинаковым шагом,
    // а ep — момент (мс от 1970 г.), от которого круг считается. Так плашка на Touch Bar едет в такт с окном без обмена кадрами.
    private var seq: [Int]? = nil
    private var epoch: Double? = nil

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0).cgColor
        host.contentsGravity = .resize
        host.frame = bounds
        layer?.addSublayer(host)
        let sc = NSScreen.main?.backingScaleFactor ?? 2.0
        ph.contentsScale = sc
        ph.fontSize = 11
        ph.alignmentMode = .center
        ph.foregroundColor = NSColor(calibratedWhite: 0.6, alpha: 1.0).cgColor
        layer?.addSublayer(ph)
        textL.contentsGravity = .resize
        textClip.masksToBounds = true
        textClip.addSublayer(textL)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let clear = NSColor.clear.cgColor
        let solid = NSColor.black.cgColor
        fade.colors = [clear, solid, solid, clear]
        textClip.mask = fade
        textClip.isHidden = true
        layer?.addSublayer(textClip)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.allowedTouchTypes = .direct
        addGestureRecognizer(click)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: widthPt, height: 30)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = bounds
        ph.frame = CGRect(x: 0, y: (bounds.height - 14) / 2, width: bounds.width, height: 14)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            play()
            startScroll()
        }
    }

    // Лента кадров приходит одной картинкой: кадры лежат сеткой, cols штук в ряд
    func apply(_ body: [String: Any]) {
        guard let b64 = body["png"] as? String,
              let data = Data(base64Encoded: b64),
              let rep = NSBitmapImageRep(data: data),
              let big = rep.cgImage else { return }
        if let w = (body["w"] as? NSNumber)?.doubleValue { widthPt = CGFloat(w) }
        let n = max(1, (body["n"] as? NSNumber)?.intValue ?? 1)
        let cols = max(1, min(n, (body["cols"] as? NSNumber)?.intValue ?? n))
        let rows = (n + cols - 1) / cols
        let fw = big.width / cols
        let fh = big.height / rows
        if fw < 2 || fh < 2 { return }
        var arr: [CGImage] = []
        for i in 0..<n {
            let r = CGRect(x: (i % cols) * fw, y: (i / cols) * fh, width: fw, height: fh)
            if let f = big.cropping(to: r) { arr.append(f) }
        }
        if arr.isEmpty { return }
        frames = arr
        period = (body["p"] as? NSNumber)?.doubleValue ?? 2.0
        if let sq = body["seq"] as? [NSNumber], sq.count > 1 {
            seq = sq.map { $0.intValue }
            epoch = (body["ep"] as? NSNumber)?.doubleValue
        } else {
            seq = nil
            epoch = nil
        }
        ph.isHidden = true

        // длинный текст: он не влезает в плашку, поэтому его гоняет программа туда-сюда
        if let tp = body["tp"] as? String,
           let td = Data(base64Encoded: tp),
           let trep = NSBitmapImageRep(data: td),
           let timg = trep.cgImage,
           let tx = (body["tx"] as? NSNumber)?.doubleValue,
           let tw = (body["tw"] as? NSNumber)?.doubleValue,
           let cw = (body["cw"] as? NSNumber)?.doubleValue {
            let pad: CGFloat = 4
            let txp = CGFloat(tx) / 2
            let cwp = CGFloat(cw) / 2
            let twp = CGFloat(tw) / 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            textClip.frame = CGRect(x: txp - pad, y: 0, width: cwp + pad * 2, height: 30)
            fade.frame = textClip.bounds
            let edge = NSNumber(value: Double(pad / max(1, textClip.bounds.width)))
            fade.locations = [NSNumber(value: 0.0), edge, NSNumber(value: 1.0 - edge.doubleValue), NSNumber(value: 1.0)]
            textL.contents = timg
            textL.frame = CGRect(x: pad, y: 0, width: twp, height: 30)
            textClip.isHidden = false
            CATransaction.commit()
            scrollDist = max(0, twp - cwp + 2)
        } else {
            textClip.isHidden = true
            scrollDist = 0
            textL.removeAllAnimations()
        }
        play()
        startScroll()
    }

    private func play() {
        host.removeAllAnimations()
        guard let first = frames.first else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.contents = first
        CATransaction.commit()
        if frames.count > 1 {
            let a = CAKeyframeAnimation(keyPath: "contents")
            if let sq = seq {
                let last = frames.count - 1
                a.values = sq.map { frames[max(0, min($0, last))] }
            } else {
                a.values = frames
            }
            a.calculationMode = .discrete
            a.duration = period
            a.repeatCount = Float.infinity
            a.isRemovedOnCompletion = false
            // ролик по часам: начинаем с того места круга, где он сейчас идёт у окна
            if seq != nil, let ep = epoch, period > 0.5 {
                let cyc = period * 1000.0
                let nowMs = Date().timeIntervalSince1970 * 1000.0
                var ph = (nowMs - ep).truncatingRemainder(dividingBy: cyc)
                if ph < 0 { ph += cyc }
                a.timeOffset = ph / 1000.0
            }
            host.add(a, forKey: "frames")
        }
    }

    private func startScroll() {
        textL.removeAllAnimations()
        if textClip.isHidden || scrollDist < 1 { return }
        let speed: CGFloat = 28
        let pause: Double = 1.1
        let mv = Double(scrollDist / speed)
        let total = 2 * (mv + pause)
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        let dist = Double(scrollDist)
        a.values = [NSNumber(value: 0.0), NSNumber(value: 0.0), NSNumber(value: -dist), NSNumber(value: -dist), NSNumber(value: 0.0)]
        a.keyTimes = [NSNumber(value: 0.0), NSNumber(value: pause / total), NSNumber(value: (pause + mv) / total),
                      NSNumber(value: (2 * pause + mv) / total), NSNumber(value: 1.0)]
        a.timingFunctions = [CAMediaTimingFunction(name: .linear),
                             CAMediaTimingFunction(name: .easeInEaseOut),
                             CAMediaTimingFunction(name: .linear),
                             CAMediaTimingFunction(name: .easeInEaseOut)]
        a.duration = total
        a.repeatCount = Float.infinity
        a.isRemovedOnCompletion = false
        textL.add(a, forKey: "scroll")
    }

    private func fireTap(_ fx: CGFloat) {
        if onTap == nil && onTapAt == nil { return }
        if Date().timeIntervalSince(lastTap) < 0.3 { return }
        lastTap = Date()
        if let f = onTapAt {
            f(max(0, min(1, fx)))
        } else {
            onTap?()
        }
    }

    @objc private func clicked(_ g: NSClickGestureRecognizer) {
        let p = g.location(in: self)
        fireTap(p.x / max(1, bounds.width))
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        alphaValue = 0.8
    }

    override func mouseUp(with event: NSEvent) {
        if pressed {
            pressed = false
            alphaValue = 1.0
            let p = convert(event.locationInWindow, from: nil)
            fireTap(p.x / max(1, bounds.width))
        }
    }
}

// Слайдер «вкинуть / сплюнуть лупик» для Touch Bar. Рисуем сами (слои Core Animation).
// Полоса в цвет фракции, бегунок это шайба выбранного вкуса, а эффекты повторяют те,
// что включены в приложении вокруг шайбы: свечение, бегущее кольцо, золотая аура, искры,
// орбита, блик, молнии, горизонт событий и узор на фоне.
final class TBSliderView: NSView {
    var onFire: (() -> Void)?
    private(set) var state = "off"

    private let H: CGFloat = 30
    private let knobD: CGFloat = 24
    private let inset: CGFloat = 3
    private let hostD: CGFloat = 30

    private var accent = TBRGB.violet
    private var fcol = TBRGB.violet
    private var lid = TBLid.violet
    private var fx: Set<String> = []
    private var progress: CGFloat = 0
    private var dragging = false
    private var fired = false
    private var grabDX: CGFloat = 0
    private var gen = 0
    private var builtW: CGFloat = 0
    private var arcTimer: Timer?

    private let clip = CALayer()
    private let track = CAGradientLayer()
    private let patternL = CALayer()
    private let fillL = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private let label = CATextLayer()
    private let arrows = CALayer()
    private var chevrons: [CAShapeLayer] = []

    private let knobHost = CALayer()
    private let glowL = CALayer()
    private let ringL = CALayer()
    private let goldL = CALayer()
    private let holeL = CALayer()
    private var holeArms: [CALayer] = []
    private let knob = CAGradientLayer()
    private let orn = CAShapeLayer()
    private let bolt = CAShapeLayer()
    private let holoClip = CALayer()
    private let holo = CAGradientLayer()
    private let orbitL = CALayer()
    private let orbitBig = CAShapeLayer()
    private let orbitSmall = CAShapeLayer()
    private var arcs: [CAShapeLayer] = []
    private let sparks = CAEmitterLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        arcTimer?.invalidate()
    }

    var preferredW: CGFloat = 200 {
        didSet { if abs(oldValue - preferredW) > 0.4 { invalidateIntrinsicContentSize() } }
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: preferredW, height: 30)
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

        patternL.opacity = 0
        clip.addSublayer(patternL)

        fillL.startPoint = CGPoint(x: 0.0, y: 0.5)
        fillL.endPoint = CGPoint(x: 1.0, y: 0.5)
        // у заливки скруглённый правый конец вокруг шайбы (раньше был прямой срез с острыми углами)
        fillL.cornerRadius = H / 2
        fillL.masksToBounds = true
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

        // шайба и всё, что вокруг неё
        knobHost.bounds = CGRect(x: 0, y: 0, width: knobD, height: knobD)
        root.addSublayer(knobHost)
        let knobRect = CGRect(x: 0, y: 0, width: knobD, height: knobD)
        let ext = CGRect(x: (knobD - hostD) / 2, y: (knobD - hostD) / 2, width: hostD, height: hostD)

        glowL.frame = knobRect
        glowL.cornerRadius = knobD / 2
        glowL.shadowOffset = CGSize(width: 0, height: 0)
        glowL.shadowPath = CGPath(ellipseIn: knobRect, transform: nil)
        glowL.opacity = 0
        knobHost.addSublayer(glowL)

        ringL.frame = ext
        ringL.isHidden = true
        knobHost.addSublayer(ringL)
        goldL.frame = ext
        goldL.isHidden = true
        goldL.shadowOffset = CGSize(width: 0, height: 0)
        goldL.shadowRadius = 2.5
        goldL.shadowOpacity = 0.7
        goldL.shadowColor = CGColor(red: 0.957, green: 0.812, blue: 0.353, alpha: 1.0)
        knobHost.addSublayer(goldL)
        holeL.frame = ext
        holeL.isHidden = true
        knobHost.addSublayer(holeL)
        for _ in 0..<9 {
            let a = CALayer()
            a.frame = holeL.bounds
            holeL.addSublayer(a)
            holeArms.append(a)
        }

        knob.frame = knobRect
        knob.cornerRadius = knobD / 2
        knob.type = .radial
        knob.startPoint = CGPoint(x: 0.35, y: 0.72)
        knob.endPoint = CGPoint(x: 1.0, y: 0.0)
        knob.borderWidth = 1.2
        knobHost.addSublayer(knob)

        orn.frame = knobRect
        orn.path = CGPath(ellipseIn: knobRect.insetBy(dx: 2.0, dy: 2.0), transform: nil)
        orn.fillColor = nil
        orn.strokeColor = NSColor(calibratedWhite: 1.0, alpha: 0.6).cgColor
        orn.lineWidth = 0.7
        orn.lineDashPattern = [1.6, 1.4]
        orn.isHidden = true
        knobHost.addSublayer(orn)

        // молния на шайбе
        let bp = CGMutablePath()
        bp.move(to: CGPoint(x: 14.2, y: 21.5))
        bp.addLine(to: CGPoint(x: 6.8, y: 12.2))
        bp.addLine(to: CGPoint(x: 11.2, y: 12.2))
        bp.addLine(to: CGPoint(x: 9.8, y: 2.8))
        bp.addLine(to: CGPoint(x: 17.4, y: 13.4))
        bp.addLine(to: CGPoint(x: 12.9, y: 13.4))
        bp.closeSubpath()
        bolt.frame = knobRect
        bolt.path = bp
        bolt.lineJoin = .round
        knobHost.addSublayer(bolt)

        // блик, который пробегает по шайбе
        holoClip.frame = knobRect
        holoClip.cornerRadius = knobD / 2
        holoClip.masksToBounds = true
        holoClip.isHidden = true
        holo.colors = [NSColor.clear.cgColor, NSColor(calibratedWhite: 1.0, alpha: 0.6).cgColor, NSColor.clear.cgColor]
        holo.locations = [0.36, 0.5, 0.64]
        holo.startPoint = CGPoint(x: 0.0, y: 0.35)
        holo.endPoint = CGPoint(x: 1.0, y: 0.65)
        holo.frame = CGRect(x: -knobD * 1.1, y: 0, width: knobD * 2.6, height: knobD)
        holoClip.addSublayer(holo)
        knobHost.addSublayer(holoClip)

        // орбита: две белые точки по кругу
        orbitL.frame = ext
        orbitL.isHidden = true
        orbitBig.frame = orbitL.bounds
        orbitBig.path = CGPath(ellipseIn: CGRect(x: hostD / 2 - 1.7, y: hostD / 2 + 12.7 - 1.7, width: 3.4, height: 3.4), transform: nil)
        orbitBig.fillColor = NSColor.white.cgColor
        orbitBig.shadowOffset = CGSize(width: 0, height: 0)
        orbitBig.shadowRadius = 3.0
        orbitBig.shadowOpacity = 1.0
        orbitSmall.frame = orbitL.bounds
        orbitSmall.path = CGPath(ellipseIn: CGRect(x: hostD / 2 - 1.1, y: hostD / 2 - 12.8 - 1.1, width: 2.2, height: 2.2), transform: nil)
        orbitSmall.fillColor = NSColor.white.cgColor
        orbitSmall.shadowOffset = CGSize(width: 0, height: 0)
        orbitSmall.shadowRadius = 2.0
        orbitSmall.shadowOpacity = 1.0
        orbitL.addSublayer(orbitBig)
        orbitL.addSublayer(orbitSmall)
        knobHost.addSublayer(orbitL)

        // молнии вокруг шайбы
        for _ in 0..<4 {
            let a = CAShapeLayer()
            a.frame = ext
            a.fillColor = nil
            a.strokeColor = NSColor.white.cgColor
            a.lineWidth = 0.9
            a.lineCap = .round
            a.lineJoin = .round
            a.shadowOffset = CGSize(width: 0, height: 0)
            a.shadowRadius = 2.5
            a.shadowOpacity = 1.0
            a.opacity = 0
            a.isHidden = true
            knobHost.addSublayer(a)
            arcs.append(a)
        }

        // искры
        sparks.frame = knobRect
        sparks.emitterPosition = CGPoint(x: knobD / 2, y: knobD / 2)
        sparks.emitterShape = .circle
        sparks.emitterMode = .outline
        sparks.emitterSize = CGSize(width: knobD, height: knobD)
        sparks.renderMode = .additive
        sparks.birthRate = 0
        knobHost.addSublayer(sparks)

        let pan = NSPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = .direct
        addGestureRecognizer(pan)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            relayout(force: true)
            applyStyle()
        } else {
            arcTimer?.invalidate()
            arcTimer = nil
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
        patternL.frame = CGRect(x: -30, y: 0, width: w + 30, height: H + 30)
        sheen.frame = CGRect(x: -60, y: 0, width: 60, height: H)
        CATransaction.commit()
        placeKnob(progress, animated: false)
        layoutLabel()
    }

    // MARK: положение шайбы и подписи

    private func placeKnob(_ p: CGFloat, animated: Bool) {
        let cx = knobCenterX(p)
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.38)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.2, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }
        knobHost.position = CGPoint(x: cx, y: H / 2)
        // конец заливки — полукруг с центром в центре шайбы, поэтому над и под шайбой нет прямых углов
        let fw: CGFloat = p < 0.02 ? 0 : min(bounds.width, cx + H / 2)
        fillL.frame = CGRect(x: 0, y: 0, width: fw, height: H)
        CATransaction.commit()
    }

    private var labelText: String {
        switch state {
        case "starting": return "Подключаю…"
        case "running": return "Сплюнуть"
        case "warn": return "VPN пропал!"
        case "stopping": return "Отключаю…"
        case "error": return "Сбой"
        default: return "Вкинуть"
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
        // подпись подгоняем под свободное место: шрифт уменьшается до 8,5 pt, и только потом срабатывает многоточие
        let txt = labelText
        let room = max(10, label.frame.width - 2)
        var fs: CGFloat = 12
        while fs > 8.5 {
            let fnt = NSFont.systemFont(ofSize: fs, weight: .semibold)
            let tw = (txt as NSString).size(withAttributes: [NSAttributedString.Key.font: fnt]).width
            if tw <= room { break }
            fs -= 0.5
        }
        label.fontSize = fs
        label.font = NSFont.systemFont(ofSize: fs, weight: .semibold)
        label.string = txt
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

    func setStyle(accent a: TBRGB, fc: TBRGB, lid l: TBLid, effects: Set<String>) {
        accent = a
        fcol = fc
        lid = l
        fx = effects
        applyStyle()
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

    // Горизонт событий: несколько светящихся вихревых колец разной толщины
    private func buildHole(_ base: TBRGB) {
        let body = base.mixed(TBRGB.white, 0.38)
        let core = base.mixed(TBRGB.white, 0.78)
        let half = hostD / 2
        for (i, layerI) in holeArms.enumerated() {
            let haze = i >= 6
            let r: CGFloat = haze ? 13.6 + CGFloat(i - 6) * 0.35 : 12.5 + CGFloat(i) * 0.36
            let th: CGFloat = haze ? 1.6 + CGFloat(i - 6) * 0.4 : 0.55 + CGFloat((i * 7) % 5) * 0.12
            let alpha: CGFloat = haze ? 0.28 : 0.85
            let img = tbRingImage(px: 128, inner: (r - th / 2) / half, outer: (r + th / 2) / half) { f in
                let k = pow(f, 1.3)
                if haze { return (base.r, base.g, base.b, alpha * k) }
                let m = pow(f, 4.0)
                return (body.r + (core.r - body.r) * m, body.g + (core.g - body.g) * m, body.b + (core.b - body.b) * m, alpha * k)
            }
            layerI.contents = img
        }
    }

    private func applyStyle() {
        let on = isOn
        var main = accent
        if state == "warn" { main = TBRGB(r: 1.0, g: 0.55, b: 0.24) }
        if state == "error" { main = TBRGB(r: 1.0, g: 0.35, b: 0.31) }
        let gold = fx.contains("gold")
        let horizon = fx.contains("horizon")
        let goldCol = TBRGB(r: 0.957, g: 0.812, b: 0.353)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.borderColor = on ? main.cg(0.95) : TBRGB.white.cg(0.16)
        fillL.colors = [main.mixed(TBRGB.black, 0.62).cg(), main.mixed(TBRGB.black, 0.22).cg()]

        // узор из молний на фоне полосы (в приложении: «Живой узор на фоне»)
        patternL.backgroundColor = NSColor(patternImage: tbBoltTile(fcol)).cgColor
        patternL.opacity = fx.contains("bg") ? 0.3 : 0

        // шайба: цвета выбранного вкуса
        knob.colors = [lid.a.cg(), lid.m.cg(), lid.b.cg()]
        knob.borderColor = lid.rim.cg()
        let light = lid.m.lum > 0.58
        bolt.fillColor = (light ? lid.b.mixed(TBRGB.black, 0.35) : lid.rim.mixed(TBRGB.white, 0.82)).cg(0.9)
        bolt.strokeColor = nil

        // свечение: цвет фракции
        glowL.backgroundColor = fcol.cg(0.25)
        glowL.shadowColor = fcol.cg()
        glowL.shadowRadius = 4.5
        glowL.shadowOpacity = 1.0
        glowL.opacity = fx.contains("glow") ? 0.6 : 0

        // кольцо фракции и золотая аура (золото прячет кольцо, горизонт прячет и то и другое)
        ringL.isHidden = !(fx.contains("ring")) || gold || horizon
        goldL.isHidden = !gold || horizon
        holeL.isHidden = !horizon
        if !ringL.isHidden { ringL.contents = tbCometImage(fcol, inner: 0.813, outer: 0.893) }
        if !goldL.isHidden { goldL.contents = tbGoldImage(inner: 0.867, outer: 0.973) }
        if !holeL.isHidden { buildHole(accent) }

        orn.isHidden = !fx.contains("lid")
        orbitL.isHidden = !fx.contains("lid")
        orbitBig.shadowColor = fcol.cg()
        orbitSmall.shadowColor = fcol.cg()
        holoClip.isHidden = !fx.contains("holo")
        let showBolt = fx.contains("bolt")
        for a in arcs {
            a.isHidden = !showBolt
            a.shadowColor = fcol.cg()
        }
        CATransaction.commit()

        // искры: у золотой ауры золотые
        let cell = CAEmitterCell()
        cell.contents = dotImage()
        cell.birthRate = 5
        cell.lifetime = 3.0
        cell.velocity = 3.5
        cell.velocityRange = 1.5
        cell.emissionLongitude = CGFloat.pi / 2
        cell.emissionRange = 0.6
        cell.scale = 0.4
        cell.scaleRange = 0.12
        cell.scaleSpeed = -0.1
        cell.alphaSpeed = -0.34
        cell.color = (gold ? TBRGB(r: 1.0, g: 0.878, b: 0.541) : fcol).cg()
        sparks.emitterCells = [cell]
        sparks.birthRate = fx.contains("spark") ? 1 : 0

        layoutLabel()
        restartAnimations()
    }

    // MARK: анимации

    private func regenArcs() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, a) in arcs.enumerated() {
            let a0 = (CGFloat(k) * 90.0 + CGFloat.random(in: 0..<40)) * CGFloat.pi / 180.0
            let path = CGMutablePath()
            for j in 0..<12 {
                let ang = a0 + CGFloat(j) * 5.5 * CGFloat.pi / 180.0
                let r = (124.0 + CGFloat.random(in: 0..<16)) / 116.0 * 12.0
                let pt = CGPoint(x: hostD / 2 + cos(ang) * r, y: hostD / 2 + sin(ang) * r)
                if j == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            a.path = path
        }
        CATransaction.commit()
    }

    private func spin(_ layerX: CALayer, _ seconds: Double, clockwise: Bool) {
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0.0
        a.toValue = clockwise ? -Double.pi * 2 : Double.pi * 2
        a.duration = seconds
        a.repeatCount = Float.infinity
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        layerX.add(a, forKey: "spin")
    }

    private func restartAnimations() {
        knobHost.removeAnimation(forKey: "pulse")
        glowL.removeAnimation(forKey: "breathe")
        glowL.removeAnimation(forKey: "breatheScale")
        ringL.removeAnimation(forKey: "spin")
        goldL.removeAnimation(forKey: "spin")
        orbitL.removeAnimation(forKey: "spin")
        for a in holeArms { a.removeAnimation(forKey: "spin") }
        holo.removeAnimation(forKey: "sweep")
        patternL.removeAnimation(forKey: "drift")
        sheen.removeAnimation(forKey: "sweep")
        for a in arcs { a.removeAnimation(forKey: "flick") }
        for c in chevrons { c.removeAnimation(forKey: "wave") }
        arcTimer?.invalidate()
        arcTimer = nil

        let on = isOn
        let busy = (state == "starting" || state == "stopping" || state == "warn")
        let w = bounds.width

        // свечение дышит: 3,2 с на круг
        if fx.contains("glow") {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.3
            a.toValue = 0.95
            a.duration = 1.6
            a.autoreverses = true
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glowL.add(a, forKey: "breathe")
            let b = CABasicAnimation(keyPath: "transform.scale")
            b.fromValue = 1.0
            b.toValue = 1.1
            b.duration = 1.6
            b.autoreverses = true
            b.repeatCount = Float.infinity
            b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glowL.add(b, forKey: "breatheScale")
        }
        if busy {
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 1.0
            a.toValue = 1.12
            a.duration = state == "warn" ? 0.25 : 0.42
            a.autoreverses = true
            a.repeatCount = Float.infinity
            knobHost.add(a, forKey: "pulse")
        }
        // кольцо фракции: оборот за 2,8 с по часовой; золото: 5,5 с
        if !ringL.isHidden { spin(ringL, 2.8, clockwise: true) }
        if !goldL.isHidden { spin(goldL, 5.5, clockwise: true) }
        // орбита: оборот за 2,8 с
        if !orbitL.isHidden { spin(orbitL, 2.8, clockwise: true) }
        // горизонт событий: вихри крутятся в разные стороны с разной скоростью
        if !holeL.isHidden {
            for (i, a) in holeArms.enumerated() {
                let speeds: [Double] = [3.6, 4.8, 5.9, 4.2, 7.1, 5.2, 9.5, 12.0, 8.0]
                spin(a, speeds[i % speeds.count], clockwise: (i % 3) != 1)
            }
        }
        // блик: полоса света проходит по шайбе слева направо, потом пауза (3,6 с)
        if fx.contains("holo") {
            let k = Double(knobD)
            let a = CAKeyframeAnimation(keyPath: "position.x")
            a.values = [-0.5 * k, 1.5 * k, 1.5 * k]
            a.keyTimes = [0.0, 0.55, 1.0]
            a.duration = 3.6
            a.repeatCount = Float.infinity
            a.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear)]
            holo.add(a, forKey: "sweep")
        }
        // узор на фоне едет вниз и вправо
        if fx.contains("bg") && w > 20 {
            let a = CABasicAnimation(keyPath: "position")
            let p0 = patternL.position
            a.fromValue = NSValue(point: NSPoint(x: p0.x, y: p0.y))
            a.toValue = NSValue(point: NSPoint(x: p0.x + 30, y: p0.y - 30))
            a.duration = 6.0
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            patternL.add(a, forKey: "drift")
        }
        // пока идёт подключение, по полосе бежит блик
        if busy {
            sheen.opacity = 1
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -30.0
            a.toValue = Double(w + 30)
            a.duration = 1.0
            a.repeatCount = Float.infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sheen.add(a, forKey: "sweep")
        } else {
            sheen.opacity = 0
        }
        // молнии: вспышки 1,1 с, каждая со своей задержкой
        if fx.contains("bolt") {
            regenArcs()
            let delays: [Double] = [0.0, 0.28, 0.61, 0.83]
            for (i, a) in arcs.enumerated() {
                let f = CAKeyframeAnimation(keyPath: "opacity")
                f.values = [0.0, 1.0, 0.15, 1.0, 0.0]
                f.keyTimes = [0.0, 0.06, 0.12, 0.18, 0.26]
                f.calculationMode = .discrete
                f.duration = 1.1
                f.repeatCount = Float.infinity
                f.beginTime = CACurrentMediaTime() + delays[i % delays.count]
                f.fillMode = .backwards
                a.add(f, forKey: "flick")
            }
            if window != nil {
                arcTimer = Timer.scheduledTimer(withTimeInterval: 0.13, repeats: true) { [weak self] _ in
                    self?.regenArcs()
                }
            }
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
        _ = on
    }

    // MARK: касание

    private func nudge() {
        let dir: CGFloat = isOn ? -1 : 1
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        a.fromValue = 0.0
        a.toValue = 7.0 * dir
        a.duration = 0.12
        a.autoreverses = true
        knobHost.add(a, forKey: "nudge")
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
            // ждём, пока окно подтвердит новое состояние; не дождались: шайба возвращается на место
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

// WebKit сам ставит на Touch Bar свою кнопку «пауза», когда на странице играет видео (например, видеозвонок).
// Она закрывает панель ЛУПИК. Страница своей панели не даёт: пусть остаётся та, что собрана программой.
final class LupikWebView: WKWebView {
    @available(macOS 10.12.2, *)
    override func makeTouchBar() -> NSTouchBar? { return nil }
}

final class LupikApp: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKUIDelegate, UNUserNotificationCenterDelegate, NSTouchBarDelegate {

    private var window: NSWindow!
    private var dragStrip: DragStrip?
    private lazy var speechEar: SpeechEar = {
        let e = SpeechEar()
        e.onEvent = { [weak self] o in self?.sendJSON("onHear", o) }
        return e
    }()
    private var web: WKWebView!
    private var timer: Timer?
    private var coreActive = false
    // Не-засыпание, пока ЛУПИК включён, держит сам движок (caffeinate в core.sh); закрытая крышка по-прежнему усыпляет, как у любого ноутбука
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
    // (при настройке панели система делает копии кнопок, поэтому держим все живые, а не одну)
    private let tbSliders = NSHashTable<TBSliderView>.weakObjects()
    private let tbPlates = NSHashTable<TBPlateView>.weakObjects()
    private let tbButtons = NSHashTable<NSButton>.weakObjects()
    private var tbPlateData: [String: [String: Any]] = [:]
    private var tbLayoutIds: [String] = ["slider", "exch", "country", "profile"]
    private var tbUse = true
    private var tbAlertStyle = 1   // какая сирена выбрана (1, 2, 3): от неё зависит вид тревоги на панели
    private let tbAlertViews = NSHashTable<TBAlertView>.weakObjects()
    private var tbAlertOn = false    // пропал VPN: на панели одна красная мигающая плашка на всю ширину
    private var tbSliderW: CGFloat = 190
    private var tbMuted = false          // звук самого ЛУПИК выключен (приходит из окна)
    private var tbNotifMuted = false     // уведомления выключены
    private var notifMuted = false
    private var autoUpdate = false       // обновляться самому, не дожидаясь нажатия «Обновить»
    private var tbState = "off"
    private var tbAccent = TBRGB.violet
    private var tbFc = TBRGB.violet
    private var tbLid = TBLid.violet
    private var tbFx: Set<String> = []
    private var tbInfo: [String: Any] = [:]
    private let tbSliderId = NSTouchBarItem.Identifier("ru.lupik.connect")
    private let tbExchId = NSTouchBarItem.Identifier("ru.lupik.exchange")
    private let tbCountryId = NSTouchBarItem.Identifier("ru.lupik.country")
    private let tbLevelId = NSTouchBarItem.Identifier("ru.lupik.level")
    private let tbProfileId = NSTouchBarItem.Identifier("ru.lupik.profile")
    private let tbRadioId = NSTouchBarItem.Identifier("ru.lupik.radio")
    private let tbSchedId = NSTouchBarItem.Identifier("ru.lupik.sched")
    private let tbBogdanId = NSTouchBarItem.Identifier("ru.lupik.bogdan")
    private let tbValeraId = NSTouchBarItem.Identifier("ru.lupik.valera")
    private let tbPenaId = NSTouchBarItem.Identifier("ru.lupik.pena")
    private let tbGenaId = NSTouchBarItem.Identifier("ru.lupik.gena")
    private let tbDanilkinId = NSTouchBarItem.Identifier("ru.lupik.danilkin")
    private let tbCgroupId = NSTouchBarItem.Identifier("ru.lupik.cgroup")
    private let tbCompId = NSTouchBarItem.Identifier("ru.lupik.comp")
    private let tbSoundId = NSTouchBarItem.Identifier("ru.lupik.sound")
    private let tbNotifId = NSTouchBarItem.Identifier("ru.lupik.notif")
    private let tbSupportId = NSTouchBarItem.Identifier("ru.lupik.support")
    private let tbAlertId = NSTouchBarItem.Identifier("ru.lupik.alert")
    private var checking = false
    private var pollTicks = 0
    private var lastAutoCheck = Date.distantPast
    private var updTimer: Timer?
    private var dlTimer: Timer?
    private var checkTimer: Timer?
    private var batTimer: Timer?
    private var batBusy = false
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
        refreshSystemIconOnce()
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
        // страница читает свои же картинки (персонажи, значки) на холст для плашки профиля и Touch Bar: без этого холст «портится» и выдаёт ошибку
        let pref = conf.preferences
        let fileKey = "allowFileAccessFromFileURLs"
        if pref.responds(to: NSSelectorFromString("_setAllowFileAccessFromFileURLs:")) {
            pref.setValue(true, forKey: fileKey)
        }
        // камера на странице из файла: без этих двух настроек WebKit может не пустить getUserMedia
        if pref.responds(to: NSSelectorFromString("_setMediaDevicesEnabled:")) {
            pref.setValue(true, forKey: "mediaDevicesEnabled")
        }
        if pref.responds(to: NSSelectorFromString("_setMediaCaptureRequiresSecureConnection:")) {
            pref.setValue(false, forKey: "mediaCaptureRequiresSecureConnection")
        }
        web = LupikWebView(frame: NSRect(x: 0, y: 0, width: 440, height: 720), configuration: conf)
        web.autoresizingMask = [.width, .height]
        web.uiDelegate = self

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 720))
        container.addSubview(web)
        let strip = DragStrip(frame: NSRect(x: 0, y: 720 - 24, width: 440, height: 24))   // только полоска над шапкой: ниже лежат плашка профиля и кнопки
        strip.autoresizingMask = [.width, .minYMargin]
        container.addSubview(strip)
        dragStrip = strip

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
        window.collectionBehavior.insert(.fullScreenPrimary)
        hideStdButtons()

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

        // Раз в минуту отдаём странице заряд батареи (у стационарного компьютера батареи нет, страница тогда молчит)
        batTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            self?.sendBattery()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
            self?.sendBattery()
        }
    }

    @objc private func checkTick() {
        autoCheckUpdate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // Окно видно или нет (свёрнуто, скрыто, закрыто другими окнами): страница по этому ставит анимации на паузу
    func windowDidChangeOcclusionState(_ notification: Notification) {
        let vis = window.occlusionState.contains(.visible)
        js("window.lupik && window.lupik.onVis && window.lupik.onVis(" + (vis ? "true" : "false") + ")")
    }

    // Системные кнопки окна спрятаны: вместо них приглушённые кнопки на самой странице (цветные при наведении)
    private func hideStdButtons() {
        for t in [NSWindow.ButtonType.closeButton, NSWindow.ButtonType.miniaturizeButton, NSWindow.ButtonType.zoomButton] {
            window.standardWindowButton(t)?.isHidden = true
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        hideStdButtons()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        hideStdButtons()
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
        } else if cmd == "hideWindow" {
            window?.orderOut(nil)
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
        } else if cmd == "tbPlate" {
            tbSetPlate(body)
        } else if cmd == "tbLayout" {
            tbSetLayout(body)
        } else if cmd == "tbalert" {
            tbSetAlert(((body["on"] as? NSNumber)?.intValue ?? 0) != 0, style: (body["s"] as? NSNumber)?.intValue ?? 1)
        } else if cmd == "radiotrack" {
            radioTrack(name: (body["f"] as? String) ?? "")
        } else if cmd == "nmute" {
            notifMuted = ((body["on"] as? NSNumber)?.intValue ?? 0) == 1
            logNotify(notifMuted ? "уведомления выключены" : "уведомления включены")
        } else if cmd == "autoUpd" {
            autoUpdate = ((body["on"] as? NSNumber)?.intValue ?? 0) == 1
        } else if cmd == "copyLog" {
            copyLog()
        } else if cmd == "win" {
            // кнопки окна со страницы: закрыть (спрятать), свернуть, во весь экран
            let a = (body["a"] as? String) ?? ""
            if a == "close" {
                window.orderOut(nil)
            } else if a == "min" {
                window.miniaturize(nil)
            } else if a == "zoom" {
                window.toggleFullScreen(nil)
            }
        } else if cmd == "dragHole" {
            let a = CGFloat((body["a"] as? NSNumber)?.doubleValue ?? 0)
            let b = CGFloat((body["b"] as? NSNumber)?.doubleValue ?? 0)
            dragStrip?.holeA = max(0, min(1, a))
            dragStrip?.holeB = max(0, min(1, b))
        } else if cmd == "hear" {
            speechEar.setOn((body["on"] as? Bool) ?? false)
        } else if cmd == "micCheck" {
            micCheck()
        } else if cmd == "micReset" {
            micReset()
        } else if cmd == "copyText" {
            // короткий текст в буфер обмена (например, код друга)
            if let t = body["t"] as? String, t.count <= 64 {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(t, forType: .string)
            }
        } else if cmd == "uilog" {
            // короткая запись из окна (например, что сделала сирена): попадает в тот же журнал, что и уведомления
            if let t = body["t"] as? String { logNotify("[окно] " + String(t.prefix(300))) }
        } else if cmd == "camCheck" {
            camCheck()
        } else if cmd == "camReset" {
            camReset()
        } else if cmd == "camSettings" {
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(u)
            }
        } else if cmd == "micSettings" {
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(u)
            }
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

    // Камера: сначала смотрим, пускает ли система программу, и только потом включаем её в окне
    private func camCheck() {
        let st = AVCaptureDevice.authorizationStatus(for: .video)
        if st == .authorized {
            sendJSON("onCam", ["status": "ok"])
        } else if st == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    self.sendJSON("onCam", ["status": granted ? "ok" : "denied"])
                }
            }
        } else if st == .restricted {
            sendJSON("onCam", ["status": "restricted"])
        } else {
            sendJSON("onCam", ["status": "denied"])
        }
    }

    // После обновления программа получает новую подпись, и старое разрешение на камеру перестаёт подходить. Стираем его и спрашиваем заново.
    private func camReset() {
        let bid = Bundle.main.bundleIdentifier ?? "local.lupik.gateway"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", "Camera", bid]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            do {
                try p.run()
                p.waitUntilExit()
            } catch {
            }
            DispatchQueue.main.async { self.camCheck() }
        }
    }

    // Микрофон для звонка в отряде: то же, что с камерой. Сначала смотрим, пускает ли система, потом включаем в окне
    private func micCheck() {
        let st = AVCaptureDevice.authorizationStatus(for: .audio)
        if st == .authorized {
            sendJSON("onMic", ["status": "ok"])
        } else if st == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    self.sendJSON("onMic", ["status": granted ? "ok" : "denied"])
                }
            }
        } else if st == .restricted {
            sendJSON("onMic", ["status": "restricted"])
        } else {
            sendJSON("onMic", ["status": "denied"])
        }
    }

    // После обновления подпись программы новая, и старое разрешение на микрофон не подходит: стираем и спрашиваем заново
    private func micReset() {
        let bid = Bundle.main.bundleIdentifier ?? "local.lupik.gateway"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", "Microphone", bid]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            do {
                try p.run()
                p.waitUntilExit()
            } catch {
            }
            DispatchQueue.main.async { self.micCheck() }
        }
    }

    // Окно открылось: сообщаем версию и, если только что обновились, результат
    private func sendHello() {
        sendJSON("onVersion", ["version": appVersion, "build": appBuild, "configured": updateSource() != nil, "touchbar": deviceHasTouchBar()])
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
                    // сам по себе обновляется, только если это включено и туннель сейчас не работает —
                    // чтобы не оборвать игру и не выскакивать с ошибкой "сначала скиньте лупик"
                    if self.autoUpdate && !self.starting && !self.coreActive {
                        self.applyUpdate()
                    }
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
        dlTimer?.invalidate()
        dlTimer = nil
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
        sendJSON("onUpdate", ["kind": "progress", "phase": "dl", "text": "Скачиваю обновление…", "got": 0, "total": 0, "est": 0, "sec": 0])
        let currentBuild = appBuild
        let lastZip = UserDefaults.standard.integer(forKey: "lupik.lastZip")
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        req.setValue("Lupik/" + appVersion, forHTTPHeaderField: "User-Agent")
        let dlTask = URLSession.shared.downloadTask(with: req) { tmp, resp, err in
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
                    if size < 10_000 || size > 400_000_000 {
                        problem = "Скачанный архив выглядит неправильно"
                    } else {
                        // запоминаем размер: в следующий раз по нему покажем, сколько осталось качать
                        UserDefaults.standard.set(size, forKey: "lupik.lastZip")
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
        }
        dlTask.resume()
        // ход загрузки: раз в 0,4 с говорим окну, сколько байт пришло (размер архива GitHub часто не сообщает)
        let dlStart = Date()
        dlTimer?.invalidate()
        dlTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self, weak dlTask] tm in
            guard let self = self, let task = dlTask, task.state == .running else {
                tm.invalidate()
                return
            }
            let got = Int(task.countOfBytesReceived)
            let total = Int(max(0, task.countOfBytesExpectedToReceive))
            self.sendJSON("onUpdate", ["kind": "progress", "phase": "dl", "text": "Скачиваю обновление…", "got": got, "total": total, "est": lastZip, "sec": Date().timeIntervalSince(dlStart)])
        }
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
        sendJSON("onUpdate", ["kind": "progress", "phase": "build", "text": "Собираю новую версию. Это около минуты…"])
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
            sendJSON("onUpdate", ["kind": "progress", "phase": "install", "text": "Ставлю новую версию. Окно сейчас перезапустится…"])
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

    // Заряд батареи: пока ЛУПИК включён, устройство не засыпает, и на батарее оно садится быстрее обычного.
    // Читаем системную команду pmset в фоне и отдаём странице: has — есть ли батарея, pct — заряд, ac — подключено ли питание.
    private func sendBattery() {
        if batBusy { return }
        batBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let me = self else { return }
            let info = me.readBattery()
            DispatchQueue.main.async {
                me.batBusy = false
                me.sendJSON("onBattery", info)
            }
        }
    }

    private func readBattery() -> [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "batt"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return ["has": false] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        // У стационарного компьютера строки про встроенную батарею нет
        if !text.contains("InternalBattery") { return ["has": false] }
        var pct = -1
        if let r = text.range(of: "[0-9]{1,3}%", options: .regularExpression) {
            pct = Int(text[r].dropLast()) ?? -1
        }
        if pct < 0 { return ["has": false] }
        let onBattery = text.contains("'Battery Power'")
        return ["has": true, "pct": pct, "ac": !onBattery]
    }

    // Радио «Голос Пустоши»: треки лежат внутри программы (ui/tracks). Страница просит файл, мы читаем его и отдаём
    // содержимое строкой base64; играет страница сама через Web Audio, поэтому macOS не показывает плеер на Touch Bar.
    private func radioTrack(name: String) {
        let okName = name.range(of: "^[A-Za-z0-9._-]{1,40}$", options: .regularExpression) != nil
        guard okName, let res = Bundle.main.resourceURL else {
            sendJSON("onRadio", ["f": name, "err": 1])
            return
        }
        let url = res.appendingPathComponent("ui").appendingPathComponent("tracks").appendingPathComponent(name)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: url)
            DispatchQueue.main.async {
                if let d = data, d.count > 0 {
                    self.sendJSON("onRadio", ["f": name, "b64": d.base64EncodedString()])
                } else {
                    self.sendJSON("onRadio", ["f": name, "err": 1])
                }
            }
        }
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
        // «Тишина»: ничего не показываем (число на значке в Dock остаётся). Проверку уведомлений из меню это не касается
        if notifMuted && !reportDenied {
            logNotify("тишина, не показываю: " + title)
            done?(false)
            return
        }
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

    // Камера для кнопки «Сфотографироваться» в профиле: страница просит доступ, система сама спросит разрешение
    @available(macOS 12.0, *)
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.grant)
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
        tbRebuild()
    }

    // Панель собираем сами по списку кнопок из окна (системную настройку не используем: она на английском и занимает весь экран)
    private func tbIdent(_ k: String) -> NSTouchBarItem.Identifier? {
        switch k {
        case "slider": return tbSliderId
        case "exch": return tbExchId
        case "country": return tbCountryId
        case "level": return tbLevelId
        case "profile": return tbProfileId
        case "radio": return tbRadioId
        case "sched": return tbSchedId
        case "bogdan": return tbBogdanId
        case "valera": return tbValeraId
        case "pena": return tbPenaId
        case "gena": return tbGenaId
        case "danilkin": return tbDanilkinId
        case "cgroup": return tbCgroupId
        case "comp": return tbCompId
        case "sound": return tbSoundId
        case "notif": return tbNotifId
        case "support": return tbSupportId
        case "space": return NSTouchBarItem.Identifier.flexibleSpace
        default: return nil
        }
    }

    private func tbRebuild() {
        let bar = NSTouchBar()
        bar.delegate = self
        var items: [NSTouchBarItem.Identifier] = []
        // «Использовать Touch Bar» выключено: от программы на панели ничего нет
        if tbUse {
            if tbAlertOn {
                // пропал VPN: вместо всех кнопок одна тревожная плашка на всю ширину
                items.append(tbAlertId)
            } else {
                for k in tbLayoutIds {
                    if let i = tbIdent(k) { items.append(i) }
                }
                if !items.contains(tbSliderId) { items.insert(tbSliderId, at: 0) }
            }
        }
        bar.defaultItemIdentifiers = items
        window.touchBar = bar
    }

    // Из окна пришёл новый набор кнопок и ширина бегунка
    private func tbSetLayout(_ body: [String: Any]) {
        var ids: [String] = []
        if let arr = body["ids"] as? [Any] {
            for x in arr {
                if let t = x as? String { ids.append(t) }
            }
        }
        let sw = (body["sw"] as? NSNumber)?.doubleValue ?? 200.0
        tbSliderW = CGFloat(max(130.0, min(260.0, sw)))
        for v in tbSliders.allObjects { v.preferredW = tbSliderW }
        let use = ((body["use"] as? NSNumber)?.intValue ?? 1) != 0
        if ids != tbLayoutIds || use != tbUse {
            tbLayoutIds = ids
            tbUse = use
            tbRebuild()
        }
    }

    private func tbPlateItem(_ identifier: NSTouchBarItem.Identifier, plate: String, title: String, activate: Bool, width: CGFloat = 130, showTitle: Bool = true) -> NSTouchBarItem {
        let v = TBPlateView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        v.widthPt = width
        v.plateId = plate
        v.placeholder = showTitle ? title : ""
        if plate == "radio" {
            v.onTapAt = { [weak self] fx in
                self?.tbTap(plate, activate: activate, fx: fx)
            }
        } else {
            v.onTap = { [weak self] in
                self?.tbTap(plate, activate: activate)
            }
        }
        if let d = tbPlateData[plate] { v.apply(d) }
        tbPlates.add(v)
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = v
        item.customizationLabel = title
        return item
    }

    private func tbButtonItem(_ identifier: NSTouchBarItem.Identifier, key: String, title: String) -> NSTouchBarItem {
        let b = NSButton(title: title, target: self, action: #selector(tbButtonTapped(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(key)
        b.imagePosition = .imageLeading
        b.bezelStyle = .rounded
        tbButtons.add(b)
        tbStyleButton(b)
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = b
        item.customizationLabel = title
        return item
    }

    private func tbSymbol(_ name: String) -> NSImage? {
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    private func tbStyleButton(_ b: NSButton) {
        let key = b.identifier?.rawValue ?? ""
        if key == "sound" {
            b.title = tbMuted ? "Без звука" : "Звук"
            b.image = tbSymbol(tbMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            b.bezelColor = tbMuted ? NSColor.systemRed : nil
        } else if key == "notif" {
            b.title = tbNotifMuted ? "Тишина" : "Уведомл."
            b.image = tbSymbol(tbNotifMuted ? "bell.slash.fill" : "bell.fill")
            b.bezelColor = tbNotifMuted ? NSColor.systemRed : nil
        } else if key == "support" {
            b.title = "Поддержка"
            b.image = tbSymbol("bubble.left.and.bubble.right.fill")
            b.bezelColor = nil
        }
    }

    private func tbRefreshButtons() {
        for b in tbButtons.allObjects { tbStyleButton(b) }
    }

    @objc private func tbButtonTapped(_ sender: NSButton) {
        let key = sender.identifier?.rawValue ?? ""
        tbTap(key, activate: key == "support")
    }

    // Нажали на плашку или кнопку: окно само решает, что открыть (профиль, обмен, чат, звук…)
    private func tbTap(_ id: String, activate: Bool, fx: CGFloat? = nil) {
        // Было ли окно уже на переднем плане: если да, повторное нажатие на плашку закрывает то, что она открыла
        let wasFront = NSApp.isActive && window.isVisible && !window.isMiniaturized && window.isKeyWindow
        if activate {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        let fxs = fx.map { String(format: "%.4f", Double($0)) } ?? "null"
        js("window.lupik && window.lupik.tbTap && window.lupik.tbTap('" + id + "', " + (wasFront ? "true" : "false") + ", " + fxs + ")")
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == tbAlertId {
            let v = TBAlertView(frame: NSRect(x: 0, y: 0, width: 670, height: 30))
            v.setStyle(tbAlertStyle)
            tbAlertViews.add(v)
            v.onTap = { [weak self] in
                self?.showMainWindow()
                NSApp.activate(ignoringOtherApps: true)
            }
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            item.customizationLabel = "Тревога: пропал VPN"
            return item
        }
        if identifier == tbSliderId {
            let v = TBSliderView(frame: NSRect(x: 0, y: 0, width: tbSliderW, height: 30))
            v.preferredW = tbSliderW
            v.onFire = { [weak self] in
                self?.tbToggle()
            }
            v.setStyle(accent: tbAccent, fc: tbFc, lid: tbLid, effects: tbFx)
            v.setState(tbState)
            tbSliders.add(v)
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = v
            item.customizationLabel = "Бегунок ЛУПИК"
            return item
        }
        if identifier == tbExchId {
            return tbPlateItem(identifier, plate: "exch", title: "Обмен значков", activate: true)
        }
        if identifier == tbCountryId {
            return tbPlateItem(identifier, plate: "country", title: "Шлюз", activate: true)
        }
        if identifier == tbLevelId {
            return tbPlateItem(identifier, plate: "level", title: "Фракция и уровень", activate: true)
        }
        if identifier == tbProfileId {
            return tbPlateItem(identifier, plate: "profile", title: "Профиль", activate: true)
        }
        if identifier == tbSchedId {
            return tbPlateItem(identifier, plate: "sched", title: "Расписание КВ", activate: true)
        }
        if identifier == tbRadioId {
            return tbPlateItem(identifier, plate: "radio", title: "Радио", activate: false)
        }
        if identifier == tbBogdanId {
            return tbPlateItem(identifier, plate: "bogdan", title: "Богдан", activate: false)
        }
        if identifier == tbValeraId {
            return tbPlateItem(identifier, plate: "valera", title: "Валера", activate: false)
        }
        if identifier == tbPenaId {
            return tbPlateItem(identifier, plate: "pena", title: "Пена", activate: false)
        }
        if identifier == tbGenaId {
            return tbPlateItem(identifier, plate: "gena", title: "Тони Говняно", activate: false)
        }
        if identifier == tbDanilkinId {
            return tbPlateItem(identifier, plate: "danilkin", title: "Капитан Данилкин", activate: false)
        }
        if identifier == tbCgroupId {
            return tbPlateItem(identifier, plate: "cgroup", title: "Кенты", activate: false)
        }
        if identifier == tbCompId {
            return tbPlateItem(identifier, plate: "comp", title: "Кенты", activate: false)
        }
        if identifier == tbSoundId {
            return tbPlateItem(identifier, plate: "sound", title: "Звук", activate: false, width: 38, showTitle: false)
        }
        if identifier == tbNotifId {
            return tbPlateItem(identifier, plate: "notif", title: "Уведомления", activate: false, width: 38, showTitle: false)
        }
        if identifier == tbSupportId {
            return tbPlateItem(identifier, plate: "support", title: "Чат", activate: true, width: 38, showTitle: false)
        }
        return nil
    }

    // Довели бегунок до края: делаем то же, что нажатие на шайбу в окне
    private func tbToggle() {
        logNotify("TouchBar: бегунок у края, состояние " + tbState + ", нажимаю шайбу")
        js("window.lupik && window.lupik.toggle && window.lupik.toggle()")
    }

    // Окно прислало свежую плашку (лента кадров): кладём в запас и обновляем все живые копии
    private func tbSetPlate(_ body: [String: Any]) {
        guard (body["png"] as? String) != nil else { return }
        let id = (body["id"] as? String) ?? "profile"
        tbPlateData[id] = body
        for v in tbPlates.allObjects where v.plateId == id { v.apply(body) }
    }

    // Окно сообщает: оповещение «пропал VPN» включилось или выключилось
    private func tbSetAlert(_ on: Bool, style: Int) {
        let st = (style == 2 || style == 3) ? style : 1
        if on == tbAlertOn {
            // тревога уже идёт, но сирену сменили: перерисовываем плашку на лету
            if on && st != tbAlertStyle {
                tbAlertStyle = st
                for v in tbAlertViews.allObjects { v.setStyle(st) }
            }
            return
        }
        tbAlertStyle = st
        tbAlertOn = on
        tbRebuild()
    }

    private func tbSetState(_ s: String) {
        tbState = s
        for v in tbSliders.allObjects { v.setState(s) }
    }

    // Из окна пришли цвет фракции, цвета шайбы выбранного вкуса, включённые эффекты, обмен, страна и уровень
    private func tbApply(_ body: [String: Any]) {
        tbInfo = body
        if let c = body["col"] as? String { tbAccent = TBRGB(hex: c) }
        if let c = body["fc"] as? String { tbFc = TBRGB(hex: c) } else { tbFc = tbAccent }
        if let f = body["fl"] as? [String: Any] {
            func pick(_ k: String, _ d: TBRGB) -> TBRGB {
                if let t = f[k] as? String { return TBRGB(hex: t) }
                return d
            }
            tbLid = TBLid(a: pick("a", TBLid.violet.a),
                          m: pick("m", TBLid.violet.m),
                          b: pick("b", TBLid.violet.b),
                          rim: pick("rim", TBLid.violet.rim))
        }
        let fxs = (body["fx"] as? String) ?? ""
        var set = Set<String>()
        for part in fxs.split(separator: ",") { set.insert(String(part)) }
        tbFx = set
        for v in tbSliders.allObjects {
            v.setStyle(accent: tbAccent, fc: tbFc, lid: tbLid, effects: tbFx)
        }
        tbMuted = ((body["mu"] as? NSNumber)?.intValue ?? 0) == 1
        tbNotifMuted = ((body["nm"] as? NSNumber)?.intValue ?? 0) == 1
        tbRefreshButtons()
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
        text += "== журнал уведомлений и окна ==\n" + tail("/tmp/lupik-notify.log", 40) + "\n"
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

    // Уведомления показывают значок, который система запомнила при первом знакомстве с программой, и после
    // обновления он может остаться старым. Раз на каждую сборку просим систему перечитать значок:
    // заново регистрируем программу и перезапускаем службу уведомлений (она сама тут же поднимается).
    private func refreshSystemIconOnce() {
        let key = "lupikIconRefreshedBuild"
        let build = Int((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
        if build == 0 || UserDefaults.standard.integer(forKey: key) >= build { return }
        UserDefaults.standard.set(build, forKey: key)
        let path = Bundle.main.bundlePath
        DispatchQueue.global(qos: .utility).async {
            let reg = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if FileManager.default.isExecutableFile(atPath: reg) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: reg)
                p.arguments = ["-f", path]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            let k = Process()
            k.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            k.arguments = ["NotificationCenter"]
            k.standardOutput = FileHandle.nullDevice
            k.standardError = FileHandle.nullDevice
            try? k.run()
            k.waitUntilExit()
        }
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

        /* меню «Правка»: без него в полях ввода не работают Cmd+V, Cmd+C, Cmd+A и Cmd+Z.
           Нужно, чтобы вставлять код из письма и пароль в окне входа */
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(NSMenuItem(title: "Отменить",
                                    action: Selector(("undo:")),
                                    keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Повторить",
                                  action: Selector(("redo:")),
                                  keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Вырезать",
                                    action: #selector(NSText.cut(_:)),
                                    keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Скопировать",
                                    action: #selector(NSText.copy(_:)),
                                    keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Вставить",
                                    action: #selector(NSText.paste(_:)),
                                    keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Выделить всё",
                                    action: #selector(NSText.selectAll(_:)),
                                    keyEquivalent: "a"))
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "Вид")
        viewMenu.addItem(NSMenuItem(title: "Настроить панель Touch Bar…",
                                    action: #selector(NSApplication.toggleTouchBarCustomizationPalette(_:)),
                                    keyEquivalent: ""))
        viewItem.submenu = viewMenu
        NSApp.mainMenu = mainMenu
    }
}

let application = NSApplication.shared
let lupikDelegate = LupikApp()
application.delegate = lupikDelegate
application.setActivationPolicy(.regular)
application.run()
