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
    private var tbItem: NSSliderTouchBarItem? = nil
    private var tbFired = false     // за одно движение пальца срабатываем один раз
    private var tbGen = 0           // номер последнего движения: по нему понимаем, что палец убрали
    private var tbState = "off"
    private let tbSliderId = NSTouchBarItem.Identifier("ru.lupik.connect")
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

    // MARK: Touch Bar: слайдер «вкинуть / сплюнуть лупик»

    private func setupTouchBar() {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [tbSliderId]
        window.touchBar = bar
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier != tbSliderId { return nil }
        logNotify("TouchBar: система запросила слайдер")
        let item = NSSliderTouchBarItem(identifier: identifier)
        item.slider.minValue = 0
        item.slider.maxValue = 1
        item.slider.isContinuous = true       // действия приходят, пока палец ведёт бегунок: срабатываем у края, не дожидаясь, когда палец отпустят
        item.slider.trackFillColor = NSColor(calibratedRed: 0.49, green: 0.30, blue: 1.0, alpha: 1.0)
        item.minimumSliderWidth = 320
        item.maximumSliderWidth = 640
        item.target = self
        item.action = #selector(tbSliderMoved(_:))
        tbItem = item
        tbRefresh()
        return item
    }

    private func tbIsOn() -> Bool {
        return tbState == "starting" || tbState == "running" || tbState == "warn"
    }

    // Подпись и положение бегунка соответствуют тому, что сейчас в окне
    private func tbRefresh() {
        guard let item = tbItem else { return }
        item.slider.doubleValue = tbIsOn() ? 1.0 : 0.0
        item.slider.isEnabled = (tbState != "stopping")
        switch tbState {
        case "starting": item.label = "Подключаю…"
        case "running": item.label = "← Сплюнуть лупик"
        case "warn": item.label = "VPN пропал!"
        case "stopping": item.label = "Отключаю…"
        case "error": item.label = "Сбой. Вкинуть →"
        default: item.label = "Вкинуть лупик →"
        }
    }

    private func tbSetState(_ s: String) {
        tbState = s
        tbFired = false
        tbRefresh()
    }

    // Довели бегунок до края: делаем то же, что нажатие на шайбу в окне.
    // Срабатываем сразу у края, а не когда палец отпустят: у Touch Bar «отпускание» бывает мимо бегунка, и тогда ничего не приходило.
    @objc private func tbSliderMoved(_ sender: Any?) {
        guard let item = tbItem else { return }
        let v = item.slider.doubleValue
        tbGen += 1
        let gen = tbGen
        if tbState != "stopping" && !tbFired {
            if (!tbIsOn() && v >= 0.9) || (tbIsOn() && v <= 0.1) {
                tbFired = true
                logNotify("TouchBar: бегунок у края (" + String(format: "%.2f", v) + "), состояние " + tbState + ", нажимаю шайбу")
                js("window.lupik && window.lupik.toggle && window.lupik.toggle()")
            }
        }
        // палец убрали (движений нет): бегунок возвращается туда, где он должен быть по состоянию
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if gen == self.tbGen {
                self.tbFired = false
                self.tbRefresh()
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
