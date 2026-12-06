// sema-mac — интерфейс жителя машины (sema-agent) на маке: значок у часов,
// меню, окно настроек и уведомления Сёмы.
//
// Всё решение принимает житель машины: сюда приходят строки JSON —
// состояние и уведомления, отсюда уходят нажатия и ответ «показал»
// (PROTOCOL.md). Своей памяти у приложения нет: упало и поднялось — значок
// снова расскажет то, что скажет житель машины. Запускает, держит и
// обновляет приложение тоже он.

import AppKit
import Foundation
import SwiftUI
import UserNotifications

// protocolVersion — номер разговора с жителем машины. Меняется только
// несовместимой правкой: новые виды строк и поля обе стороны пропускают
// молча.
let protocolVersion = 1

let out = FileHandle.standardOutput
let outLock = NSLock()

func say(_ v: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: v) else { return }
    outLock.lock()
    defer { outLock.unlock() }
    out.write(data)
    out.write("\n".data(using: .utf8)!)
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

// Model — что сказал житель машины. Меню и окно настроек рисуются из одного
// и того же, поэтому никогда не расходятся.
final class Model: ObservableObject {
    @Published var link = false
    @Published var since = ""
    @Published var err = ""
    @Published var waiting = 0
    @Published var address = ""
    @Published var agent = ""
    @Published var notifications = "проверяю…"

    var linkLine: String {
        let когда = since.isEmpty ? "" : " с \(since)"
        return (link ? "Сёма на связи" : "Связи с Сёмой нет") + когда
    }

    var versionsLine: String {
        "Сёма у часов \(appVersion) · житель \(agent.isEmpty ? "—" : agent)"
    }
}

// SettingsView — окно настроек: связь, версии, уведомления, журнал.
// Подключения к Сёме заводятся на экране «Агенты» в самой Сёме, здесь —
// только видно, что есть, и короткие действия.
struct SettingsView: View {
    @ObservedObject var model: Model
    let act: (String) -> Void

    var body: some View {
        Form {
            Section("Сёма") {
                LabeledContent("Связь") {
                    HStack(spacing: 6) {
                        Circle().fill(model.link ? Color.green : Color.red).frame(width: 8, height: 8)
                        Text(model.link ? "на связи" + (model.since.isEmpty ? "" : " с \(model.since)") : "нет связи")
                    }
                }
                if !model.err.isEmpty {
                    LabeledContent("Почему") {
                        Text(model.err).foregroundStyle(.secondary).textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                }
                LabeledContent("Адрес") {
                    Text(model.address.isEmpty ? "—" : model.address).textSelection(.enabled)
                }
                LabeledContent("Ждут вас") { Text("\(model.waiting)") }
                HStack {
                    Spacer()
                    Button("Переподключиться") { act("переподключиться") }
                    Button("Открыть Сёму") { act("открыть") }.keyboardShortcut(.defaultAction)
                }
            }
            Section {
                LabeledContent("Сёма у часов", value: appVersion)
                LabeledContent("Житель машины", value: model.agent.isEmpty ? "—" : model.agent)
            } header: {
                Text("Версии")
            } footer: {
                Text("Обновляются сами из выпусков на GitHub: приложение — без вопросов, житель — как выбрано на его экране в Сёме («по кнопке» или «сам»).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Уведомления") {
                LabeledContent("Центр уведомлений", value: model.notifications)
                HStack {
                    Spacer()
                    Button("Настройки уведомлений macOS…") { act("уведомления") }
                }
            }
            Section("Журнал") {
                HStack {
                    Text("Что делал житель машины: связь, хуки, обновления").foregroundStyle(.secondary)
                    Spacer()
                    Button("Открыть журнал") { act("журнал") }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class Desk: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let model = Model()
    var settings: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory) // не в Dock
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            self.checkNotifications()
        }
        draw()
        // первым делом — кто мы: житель машины пишет версию в журнал и по
        // номеру протокола решает, понимаем ли мы друг друга
        say(["вид": "привет", "версия": appVersion, "протокол": protocolVersion])
        listen()
        if let path = ProcessInfo.processInfo.environment["SEMA_MAC_SNAPSHOT"], !path.isEmpty {
            snapshot(to: path)
        }
    }

    // snapshot — проверка без рук: окно настроек картинкой в файл и выход.
    // Состояние приходит обычной строкой по stdin, как от жителя машины.
    func snapshot(to path: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.openSettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                guard let view = self.settings?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: path))) != nil else { exit(1) }
                exit(0)
            }
        }
    }

    // ---- значок и меню ----

    func draw() {
        guard let button = item.button else { return }
        let name = model.link ? "bubble.left.and.text.bubble.right" : "bubble.left.and.exclamationmark.bubble.right"
        let подпись = model.link ? "Сёма на связи" : "Связи с Сёмой нет"
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: подпись)
        button.image?.isTemplate = true
        // сколько ждёт — прямо у часов: число, когда есть что читать, и
        // точка, когда всё разобрано. Так значок отвечает, не открывая меню
        button.title = model.waiting > 0 ? " \(model.waiting)" : " •"
        button.toolTip = подпись
        item.menu = menu()
    }

    func menu() -> NSMenu {
        let m = NSMenu()
        // одна строка про связь, а не две: «на связи с 14:36» — это и есть
        // ответ на вопрос, ради которого открывают меню
        m.addItem(тихо(model.linkLine))
        if !model.err.isEmpty {
            m.addItem(тихо(model.err))
        }
        m.addItem(.separator())
        if model.waiting > 0 {
            // число ведёт туда, где эти записи: на «Уведомления»
            m.addItem(пункт("Ждут вас: \(model.waiting)", #selector(openNotifications)))
        }
        m.addItem(пункт("Открыть Сёму", #selector(openSema), key: "o"))
        m.addItem(пункт("Переподключиться", #selector(reconnect)))
        m.addItem(.separator())
        m.addItem(пункт("Настройки…", #selector(openSettings), key: ","))
        m.addItem(пункт("Открыть журнал", #selector(openLog)))
        m.addItem(.separator())
        m.addItem(тихо(model.versionsLine))
        let quit = NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp // без цели пункт рисуется с чужим значком
        quit.image = nil
        m.addItem(quit)
        return m
    }

    func пункт(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    func тихо(_ text: String) -> NSMenuItem {
        let i = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc func openSema() { say(["вид": "нажали", "экран": "ask"]) }
    @objc func openNotifications() { say(["вид": "нажали", "экран": "notifications"]) }
    @objc func reconnect() { say(["вид": "пункт", "что": "переподключиться"]) }
    @objc func openLog() { say(["вид": "пункт", "что": "журнал"]) }

    // ---- окно настроек ----

    @objc func openSettings() {
        checkNotifications()
        if settings == nil {
            let view = SettingsView(model: model) { [weak self] what in self?.act(what) }
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .preferredContentSize
            let w = NSWindow(contentViewController: host)
            w.title = "Сёма у часов"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        // приложение живёт без Dock: окно не выйдет вперёд, пока не
        // попросить систему сделать приложение активным
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func act(_ what: String) {
        switch what {
        case "открыть": openSema()
        case "переподключиться": reconnect()
        case "журнал": openLog()
        case "уведомления":
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        default: break
        }
    }

    func checkNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let text: String
            switch s.authorizationStatus {
            case .authorized: text = "разрешены"
            case .provisional: text = "тихо, без баннеров"
            case .denied: text = "запрещены — включите в настройках macOS"
            case .notDetermined: text = "ещё не спрашивали"
            default: text = "неизвестно"
            }
            DispatchQueue.main.async { self.model.notifications = text }
        }
    }

    // ---- разговор с жителем машины ----

    func listen() {
        DispatchQueue.global(qos: .utility).async {
            while let line = readLine(strippingNewline: true) {
                guard let data = line.data(using: .utf8),
                      let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                DispatchQueue.main.async { self.take(msg) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) } // труба закрылась — уходим
        }
    }

    func take(_ msg: [String: Any]) {
        switch msg["вид"] as? String {
        case "состояние":
            model.link = msg["связь"] as? Bool ?? false
            model.since = msg["с"] as? String ?? model.since
            model.err = msg["ошибка"] as? String ?? ""
            model.waiting = msg["ждут"] as? Int ?? 0
            model.address = msg["адрес"] as? String ?? model.address
            model.agent = msg["житель"] as? String ?? model.agent
            draw()
        case "уведомление":
            show(msg)
        default:
            break
        }
    }

    func show(_ msg: [String: Any]) {
        let id = msg["id"] as? Int ?? 0
        let content = UNMutableNotificationContent()
        content.title = msg["заголовок"] as? String ?? "Сёма"
        content.body = msg["текст"] as? String ?? ""
        content.userInfo = ["экран": msg["экран"] as? String ?? "notifications"]
        if (msg["уровень"] as? String) == "alert" { content.sound = .default }
        let req = UNNotificationRequest(identifier: "sema-\(id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            if let error {
                say(["вид": "показал", "id": id, "ок": false, "почему": error.localizedDescription])
            } else {
                say(["вид": "показал", "id": id, "ок": true])
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let screen = response.notification.request.content.userInfo["экран"] as? String ?? "notifications"
        say(["вид": "нажали", "экран": screen])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

let app = NSApplication.shared
let desk = Desk()
app.delegate = desk
app.run()
