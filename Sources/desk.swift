// Sema Desk — приложение агента Сёмы (sema-agent) на маке: значок в строке меню,
// меню, окно настроек и уведомления Сёмы.
//
// Всё решение принимает агент: сюда приходят строки JSON —
// состояние и уведомления, отсюда уходят нажатия и ответ «показал»
// (PROTOCOL.md). Своей памяти у приложения нет: упало и поднялось — значок
// снова расскажет то, что скажет агент. Запускает, держит и
// обновляет приложение тоже он.

import AppKit
import Combine
import Foundation
import SwiftUI
import UserNotifications

// protocolVersion — номер разговора с агентом. Меняется только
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

// Model — что сказал агент. Меню и окно настроек рисуются из одного
// и того же, поэтому никогда не расходятся.
final class Model: ObservableObject {
    @Published var link = false
    @Published var since = ""
    @Published var err = ""
    @Published var waiting = 0
    @Published var address = ""
    @Published var agent = ""
    // версия главной Сёмы — «Служба» в строке версий; агент и
    // Сёма до 9 декабря 2026 её не присылают
    @Published var sema = ""
    @Published var notifications = "проверяю…"
    // обновления: «Обновлять само» у приложения (живёт у агента), новые
    // версии, которые ждут кнопки, экран агента в Сёме и итог попытки
    @Published var appAuto = true
    @Published var appNewer = ""
    @Published var agentNewer = ""
    @Published var agentPage = ""
    @Published var updateErr = ""
    // что идёт прямо сейчас («Ставлю агента 1.0.10: 3,1 из 12 МБ») и чем
    // кончилось без ошибки («Обновлений нет · 20:45»); у агента до 1.0.11
    // этих полей нет, и окно молчит, как раньше
    @Published var updating = ""
    @Published var updateNote = ""

    var hasUpdate: Bool { !appNewer.isEmpty || !agentNewer.isEmpty }

    // несколько Сём: агент с 1.0.5 присылает список; без него окно
    // рисует одну Сёму, как раньше
    @Published var knowsSemas = false
    @Published var semas: [SemaRow] = []
    @Published var folders: [FolderRow] = []
    // подключение из окна: идёт, ошибка, имя подключённой
    @Published var adding = false
    @Published var addErr = ""
    @Published var addDone = ""

    var extras: [SemaRow] { semas.filter { !$0.main } }
    var noSema: Bool { knowsSemas && semas.isEmpty }

    var linkLine: String {
        let когда = since.isEmpty ? "" : " с \(since)"
        return (link ? "Сёма на связи" : "Связи с Сёмой нет") + когда
    }

    // versionsLine — три части системы одной строкой, подписи с заглавной
    // (решение владельца 9 декабря 2026): UI — это приложение, Служба —
    // Сёма на сервере, Агент — сервис агента на этом маке
    var versionsLine: String {
        "UI \(appVersion) · Служба \(sema.isEmpty ? "—" : sema) · Агент \(agent.isEmpty ? "—" : agent)"
    }
}

// SemaRow — одна Сёма в окне: агент держит провод к каждой.
struct SemaRow: Identifiable {
    let id: String // ключ; "" — главная
    var name = ""
    var address = ""
    var link = false
    var since = ""
    var err = ""
    var waiting = 0
    var main = false
    var agentName = ""

    var linkLine: String {
        link ? "на связи" + (since.isEmpty ? "" : " с \(since)") : "нет связи"
    }

    init(_ r: [String: Any]) {
        id = r["ключ"] as? String ?? ""
        name = r["имя"] as? String ?? id
        address = r["адрес"] as? String ?? ""
        link = r["связь"] as? Bool ?? false
        since = r["с"] as? String ?? ""
        err = r["ошибка"] as? String ?? ""
        waiting = r["ждут"] as? Int ?? 0
        main = r["главная"] as? Bool ?? id.isEmpty
        agentName = r["агент_имя"] as? String ?? ""
    }
}

// FolderRow — папка, память которой идёт не в главную Сёму.
struct FolderRow: Identifiable {
    let id: String // путь
    var sema: String
}

// AddForm — поля «Добавить Сёму». Объектом, а не @State: плагина
// макросов SwiftUI в Command Line Tools нет.
final class AddForm: ObservableObject {
    @Published var open = false
    @Published var address = ""
    @Published var code = ""
    @Published var link = ""
    @Published var more = false

    var ready: Bool {
        !address.trimmingCharacters(in: .whitespaces).isEmpty && !code.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func clear() {
        open = false
        address = ""
        code = ""
        link = ""
        more = false
    }
}

// LogEntry — запись журнала агента: раздел и уровень назвал агент.
struct LogEntry: Identifiable {
    let id: Int
    let at: String // «2026-09-07 07:39:04»
    let section: String
    let level: String
    let text: String
    // где это чинится: подпись кнопки и экран Сёмы или «macos:…»; пусто —
    // настройкой не исправить
    var fixLabel = ""
    var fixScreen = ""
    // key — текст в нижнем регистре для поиска: считается один раз при
    // приёме, а не на каждую букву поиска по всем записям
    var key = ""
}

// Journal — записи журнала агента в окне. Агент отдаёт их кусками по
// смещению в файле: первый раз хвост, дальше только новое.
final class Journal: ObservableObject {
    @Published var entries: [LogEntry] = [] // от старых к новым
    @Published var problem = ""
    var end: Int64 = -1
    var nextID = 0
    var asked: Date?
    let keep = 20000

    func request() {
        if let asked, Date().timeIntervalSince(asked) < 5 { return } // ответ ещё в пути
        asked = Date()
        say(["вид": "журнал?", "после": end, "сколько": 5000])
    }

    // stale — ответа нет: старый агент журнал не отдаёт
    func checkStale() {
        if let asked, Date().timeIntervalSince(asked) > 5, entries.isEmpty, problem.isEmpty {
            problem = "Агент не отдаёт журнал — он старше этого приложения и обновится сам. Пока журнал открывается файлом."
        }
    }

    // take — ответ агента. Окно спрашивает раз в две секунды, и чаще всего
    // ответ пустой: тогда не публикуется ничего, а записи — одним
    // присваиванием. Каждая публикация перерисовывает окно, а с двадцатью
    // тысячами записей перерисовка не бесплатна.
    func take(_ msg: [String: Any]) {
        asked = nil
        let err = msg["ошибка"] as? String ?? ""
        let now = err.isEmpty ? "" : "Журнал не прочитан: \(err)"
        if problem != now { problem = now }
        let fresh = (msg["сначала"] as? Bool) == true
        let raw = msg["записи"] as? [[String: Any]] ?? []
        if fresh || !raw.isEmpty {
            var next = fresh ? [] : entries
            next.reserveCapacity(next.count + raw.count)
            for r in raw {
                let fix = r["настроить"] as? [String: Any]
                let text = r["текст"] as? String ?? ""
                next.append(LogEntry(id: nextID, at: r["время"] as? String ?? "",
                                     section: r["раздел"] as? String ?? "прочее",
                                     level: r["уровень"] as? String ?? "обычное",
                                     text: text,
                                     fixLabel: fix?["подпись"] as? String ?? "",
                                     fixScreen: fix?["экран"] as? String ?? "",
                                     key: text.lowercased()))
                nextID += 1
            }
            if next.count > keep { next.removeFirst(next.count - keep) }
            entries = next
        }
        if let n = msg["конец"] as? NSNumber { end = n.int64Value }
    }
}

// JournalFix — «Нужно настроить»: одна кнопка на экран, сколько раз и
// когда последний.
struct JournalFix {
    let screen: String
    let label: String
    var count: Int
    var last: String
}

// JournalPicture — что окно журнала показывает: строки по фильтру (свежие
// сверху), счётчики разделов, «Нужно настроить» и сводка за сегодня.
struct JournalPicture {
    // tableRows — больше строк таблица не получает. Таблица SwiftUI на
    // каждое обновление обходит все свои строки, даже если пришли три
    // новые: на 20 000 строк окно замирало на 0,2 с каждые две секунды
    // слежения и на 0,3–0,7 с на букву поиска; на 2000 — до 25 мс при
    // слежении и до 70 мс на букву. Счётчики и сводка считаются по всем
    // записям, старые находит поиск.
    static let tableRows = 2000

    var rows: [LogEntry] = []
    var matched = 0 // сколько записей подходит под фильтр, rows — их свежая часть
    var counts: [String: Int] = [:]
    var fixes: [JournalFix] = []
    var errors = 0, drops = 0, todayAll = 0

    // make — один проход по записям. Счётчики разделов считаются с
    // уровнем и поиском, но без выбора разделов: иначе невыбранный раздел
    // показывал бы ноль.
    static func make(_ entries: [LogEntry], search: String, level: String,
                     sections: Set<String>, today: String) -> JournalPicture {
        var p = JournalPicture()
        let q = search.lowercased()
        var rows: [LogEntry] = []
        var fixIndex: [String: Int] = [:]
        for e in entries {
            if !e.fixScreen.isEmpty {
                if let i = fixIndex[e.fixScreen] {
                    p.fixes[i].count += 1
                    p.fixes[i].last = e.at
                } else {
                    fixIndex[e.fixScreen] = p.fixes.count
                    p.fixes.append(JournalFix(screen: e.fixScreen, label: e.fixLabel, count: 1, last: e.at))
                }
            }
            if e.at.hasPrefix(today) {
                p.todayAll += 1
                if e.level == "ошибка" { p.errors += 1 }
                if e.section == "связь" && e.level != "обычное" { p.drops += 1 }
            }
            if level != "все" && e.level != level { continue }
            if !q.isEmpty && !e.key.contains(q) { continue }
            p.counts[e.section, default: 0] += 1
            if sections.isEmpty || sections.contains(e.section) { rows.append(e) }
        }
        p.matched = rows.count
        p.rows = Array(rows.suffix(tableRows).reversed())
        return p
    }
}

// JournalScreen — картина окна журнала. Пересчитывается в стороне от
// главного потока и только когда поменялись записи или фильтр; поиск — с
// паузой после последней буквы. Раньше всё считалось заново в каждой
// перерисовке окна, а она бывает и от выбора строки: с двадцатью тысячами
// записей окно замирало на треть секунды на каждую букву поиска.
final class JournalScreen: ObservableObject {
    @Published private(set) var picture = JournalPicture()
    // table — номер таблицы окна. Меняется, когда строки сменились
    // целиком: другой фильтр, первый ответ агента, новых записей больше,
    // чем помещается в таблицу. Тогда окно ставит таблицу заново, а не
    // разбирает разницу: на разнице в тысячи строк AppKit сам, из пересчёта
    // высоты строк, пишет «reentrant operation in its NSTableView delegate» —
    // без нашего кода в стеке — и обещает со временем сделать это падением.
    @Published private(set) var table = 0
    private var shownFilter = ""
    private var bag: [AnyCancellable] = []
    private let queue = DispatchQueue(label: "journal.picture", qos: .userInitiated)
    private var generation = 0

    init(journal: Journal, filter: JournalFilter) {
        let search = filter.$search.removeDuplicates()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
        Publishers.CombineLatest4(journal.$entries, search,
                                  filter.$level.removeDuplicates(), filter.$sections.removeDuplicates())
            .sink { [weak self] entries, search, level, sections in
                self?.recount(entries, search, level, sections)
            }
            .store(in: &bag)
    }

    private func recount(_ entries: [LogEntry], _ search: String, _ level: String, _ sections: Set<String>) {
        generation += 1
        let gen = generation
        let today = dayFormat.string(from: Date())
        let shown = search + "\u{1F}" + level + "\u{1F}" + sections.sorted().joined(separator: ",")
        queue.async { [weak self] in
            let p = JournalPicture.make(entries, search: search, level: level, sections: sections, today: today)
            DispatchQueue.main.async {
                // пока считали, фильтр или записи успели смениться — эта
                // картина уже не нужна
                guard let self, gen == self.generation else { return }
                // прежняя верхняя строка пропала — строки сменились целиком
                let replaced = self.picture.rows.first.map { top in !p.rows.contains { $0.id == top.id } } ?? !p.rows.isEmpty
                if replaced || shown != self.shownFilter {
                    self.shownFilter = shown
                    self.table += 1
                }
                self.picture = p
            }
        }
    }
}

let sectionTitles: [(String, String)] = [
    ("связь", "Связь"), ("память", "Память"), ("код", "Код"), ("обновления", "Обновления"),
    ("уведомления", "Уведомления"), ("шлюз", "Шлюз"), ("прочее", "Прочее"),
]

func sectionTitle(_ s: String) -> String { sectionTitles.first { $0.0 == s }?.1 ?? s }

func levelColor(_ l: String) -> Color {
    switch l {
    case "ошибка": return .red
    case "внимание": return .orange
    default: return .green
    }
}

let dayFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

// shortTime — «сегодня 15:17:44», «вчера 15:17», «07.09 07:39»
func shortTime(_ at: String) -> String {
    let parts = at.split(separator: " ")
    guard parts.count == 2 else { return at }
    let day = String(parts[0]), time = String(parts[1])
    let today = dayFormat.string(from: Date())
    let yesterday = dayFormat.string(from: Date().addingTimeInterval(-86400))
    if day == today { return "сегодня " + time }
    if day == yesterday { return "вчера " + time.prefix(5) }
    let d = day.split(separator: "-")
    return d.count == 3 ? "\(d[2]).\(d[1]) " + time.prefix(5) : at
}

// JournalFilter — что выбрано в окне журнала. Не @State: в новом SDK это
// макрос, а swiftc из Command Line Tools плагина макросов SwiftUI не
// знает — приложение должно собираться и без Xcode.
final class JournalFilter: ObservableObject {
    @Published var search = ""
    @Published var level = "все"
    @Published var sections: Set<String> = []
    @Published var selection = Set<LogEntry.ID>()
}

// JournalView — окно журнала: поиск, уровень, разделы, сводка за сегодня,
// свежие записи сверху.
struct JournalView: View {
    @ObservedObject var journal: Journal
    @Binding var follow: Bool
    @ObservedObject var filter: JournalFilter
    // картина считается в JournalScreen: тело окна только рисует
    @ObservedObject var screen: JournalScreen
    let act: (String) -> Void

    var body: some View {
        let p = screen.picture
        let shown = p.rows, counts = p.counts, fixes = p.fixes
        let errors = p.errors, drops = p.drops, todayAll = p.todayAll
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                TextField("Поиск по записям", text: $filter.search)
                    .textFieldStyle(.roundedBorder).frame(width: 240)
                Picker("Уровень", selection: $filter.level) {
                    Text("Все").tag("все")
                    Text("Ошибки").tag("ошибка")
                    Text("Внимание").tag("внимание")
                    Text("Обычное").tag("обычное")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 330)
                Spacer()
                Toggle("Следить", isOn: $follow).help("Новые записи появляются сами")
            }
            HStack(spacing: 6) {
                ForEach(sectionTitles.filter { counts[$0.0, default: 0] > 0 || filter.sections.contains($0.0) }, id: \.0) { s in
                    Toggle(isOn: Binding(
                        get: { filter.sections.contains(s.0) },
                        set: { on in if on { filter.sections.insert(s.0) } else { filter.sections.remove(s.0) } }
                    )) {
                        Text("\(s.1) · \(counts[s.0, default: 0])")
                    }
                    .toggleStyle(.button)
                }
                if !filter.sections.isEmpty {
                    Button("Все разделы") { filter.sections = [] }.buttonStyle(.link)
                }
                Spacer()
            }
            HStack(spacing: 14) {
                Label("ошибок сегодня: \(errors)", systemImage: "xmark.octagon").foregroundStyle(errors > 0 ? .red : .secondary)
                Label("обрывов связи: \(drops)", systemImage: "bolt.horizontal").foregroundStyle(drops > 0 ? .orange : .secondary)
                Text("записей сегодня: \(todayAll)").foregroundStyle(.secondary)
            }
            .font(.callout)
            if !journal.problem.isEmpty {
                Text(journal.problem).foregroundStyle(.orange).font(.callout)
            }
            if !fixes.isEmpty {
                // что чинится настройкой: одна кнопка на экран, сколько раз
                // и когда последний — по всем загруженным записям
                HStack(spacing: 8) {
                    Text("Нужно настроить:").foregroundStyle(.secondary)
                    ForEach(fixes, id: \.screen) { f in
                        Button("\(f.label) · \(f.count)") { act("настроить:" + f.screen) }
                            .help("последний раз \(shortTime(f.last)) — откроется экран, где это настраивается")
                    }
                    Spacer()
                }
                .font(.callout)
            }
            // Выбор строки пишется после обработчика таблицы, а не в нём:
            // запись в модель тут же перерисовывает эту таблицу изнутри её
            // делегата, и macOS предупреждает «reentrant operation in its
            // NSTableView delegate» — и обещает со временем сделать это падением.
            Table(shown, selection: Binding(
                get: { filter.selection },
                set: { ids in DispatchQueue.main.async { filter.selection = ids } }
            )) {
                TableColumn("Время") { e in
                    Text(shortTime(e.at)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 110, ideal: 130, max: 160)
                TableColumn("Раздел") { e in
                    HStack(spacing: 6) {
                        Circle().fill(levelColor(e.level)).frame(width: 7, height: 7)
                        Text(sectionTitle(e.section))
                    }
                }
                .width(min: 100, ideal: 120, max: 150)
                TableColumn("Что") { e in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(e.text).lineLimit(2).help(e.text)
                            .foregroundStyle(e.level == "ошибка" ? Color.red : Color.primary)
                        if !e.fixScreen.isEmpty {
                            Spacer(minLength: 4)
                            Button(e.fixLabel + " →") { act("настроить:" + e.fixScreen) }
                                .buttonStyle(.link)
                                .help("Открыть, где это настраивается")
                        }
                    }
                }
            }
            .id(screen.table)
            .contextMenu(forSelectionType: LogEntry.ID.self) { ids in
                Button("Скопировать") { copy(ids, from: shown) }
            }
            .onCopyCommand {
                let text = lines(filter.selection, from: shown)
                return text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
            }
            HStack {
                Group {
                    if p.matched > shown.count {
                        Text("Показаны \(shown.count) свежих из \(p.matched) подходящих · всего \(journal.entries.count) · чтобы увидеть старые, уточните поиск")
                    } else {
                        Text("Показано \(shown.count) из \(journal.entries.count) · свежие сверху")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Открыть файл журнала") { act("файл журнала") }
            }
        }
        .padding(12)
        .frame(minWidth: 860, minHeight: 520)
    }

    private func lines(_ ids: Set<LogEntry.ID>, from shown: [LogEntry]) -> String {
        shown.filter { ids.contains($0.id) }.reversed()
            .map { "\($0.at) [\(sectionTitle($0.section))] \($0.text)" }.joined(separator: "\n")
    }

    private func copy(_ ids: Set<LogEntry.ID>, from shown: [LogEntry]) {
        let text = lines(ids, from: shown)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// SettingsView — окно настроек: связь, версии, уведомления, журнал.
// Подключения к Сёме заводятся на экране «Агенты» в самой Сёме, здесь —
// только видно, что есть, и короткие действия.
// SemasSection — подключённые Сёмы, «Добавить Сёму…» и первое
// подключение, когда Сём ещё нет.
struct SemasSection: View {
    @ObservedObject var model: Model
    @ObservedObject var form: AddForm
    let act: (String) -> Void

    var body: some View {
        Section {
            if model.semas.isEmpty {
                Text("Агент ещё не подключён ни к одной Сёме. В Сёме откройте «Настройки → Агенты → Пригласить», скопируйте код и вставьте его сюда вместе с адресом Сёмы.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.semas) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(s.link ? Color.green : Color.red).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(s.name).fontWeight(.medium)
                            if s.main && model.semas.count > 1 {
                                Text("главная").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            }
                        }
                        Text(s.address.isEmpty ? s.linkLine : s.address + " · " + s.linkLine)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if !s.err.isEmpty && !s.link {
                            Text(s.err).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                    if s.waiting > 0 {
                        Button("Ждут: \(s.waiting)") { act("ждут:" + s.id) }.buttonStyle(.link)
                    }
                    Button("Открыть") { act("открыть:" + s.id) }
                    Menu {
                        Button("Переподключиться") { act("переподключиться:" + s.id) }
                        if !s.agentName.isEmpty {
                            Button("Агент в этой Сёме…") { act("агент:" + s.id) }
                        }
                        if !s.main {
                            Divider()
                            Button("Убрать…") { act("убрать:" + s.id) }
                        }
                    } label: {
                        Text("···")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if form.open || model.semas.isEmpty {
                TextField("Адрес Сёмы", text: $form.address, prompt: Text(verbatim: "https://sema.example.org"))
                TextField("Код приглашения", text: $form.code, prompt: Text("из «Агенты → Пригласить»"))
                DisclosureGroup("Ещё", isExpanded: $form.more) {
                    TextField("Адрес провода", text: $form.link, prompt: Text("хост:8766 — если не тот же хост"))
                }
                if !model.addErr.isEmpty {
                    Text(model.addErr).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if model.adding {
                        ProgressView().controlSize(.small)
                        Text("Подключаю…").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !model.semas.isEmpty {
                        Button("Отмена") { form.clear(); model.addErr = "" }
                    }
                    Button("Подключить") { act("подключить") }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!form.ready || model.adding)
                }
            } else {
                HStack {
                    if !model.addDone.isEmpty {
                        Label("Подключена \(model.addDone)", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                    Spacer()
                    Button("Добавить Сёму…") { model.addDone = ""; model.addErr = ""; form.open = true }
                }
            }
        } header: {
            Text(model.semas.count > 1 ? "Сёмы" : "Сёма")
        }
    }
}

// FoldersSection — какой Сёме пишет память папка. Без назначения —
// главная, поэтому раздел нужен только при второй Сёме.
struct FoldersSection: View {
    @ObservedObject var model: Model
    let act: (String) -> Void

    var body: some View {
        Section {
            ForEach(model.folders) { f in
                HStack {
                    Text(f.id).lineLimit(1).truncationMode(.middle).help(f.id)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { f.sema },
                        set: { act("папка:" + f.id + "\u{1F}" + $0) }
                    )) {
                        Text("Главная").tag("")
                        ForEach(model.extras) { s in Text(s.name).tag(s.id) }
                        if !f.sema.isEmpty && !model.extras.contains(where: { $0.id == f.sema }) {
                            Text("\(f.sema) — не подключена").tag(f.sema)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            HStack {
                Spacer()
                Button("Добавить папку…") { act("папка+") }
            }
        } header: {
            Text("Папки")
        } footer: {
            Text("Память Claude Code и Codex из этих папок идёт в выбранную Сёму; остальные папки пишут в главную.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    let form: AddForm
    let act: (String) -> Void

    var body: some View {
        Form {
            if model.knowsSemas {
                SemasSection(model: model, form: form, act: act)
                if !model.extras.isEmpty || !model.folders.isEmpty {
                    FoldersSection(model: model, act: act)
                }
            } else {
                legacy
            }
            versions
            Section("Уведомления") {
                LabeledContent("Центр уведомлений", value: model.notifications)
                HStack {
                    Spacer()
                    Button("Настройки уведомлений macOS…") { act("уведомления") }
                }
            }
            Section("Журнал") {
                HStack {
                    Text("Что делал агент: связь, память, код, обновления — с поиском и разделами").foregroundStyle(.secondary)
                    Spacer()
                    Button("Открыть журнал") { act("журнал") }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    // legacy — агент до 1.0.5 знает одну Сёму
    @ViewBuilder var legacy: some View {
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
    }

    @ViewBuilder var versions: some View {
        Section {
            LabeledContent("UI", value: appVersion)
            Toggle("Обновлять само", isOn: Binding(
                get: { model.appAuto },
                set: { on in model.appAuto = on; act(on ? "само:да" : "само:нет") }
            ))
            if !model.appNewer.isEmpty {
                HStack {
                    Label("Есть версия \(model.appNewer)", systemImage: "arrow.down.circle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(model.updateErr.isEmpty ? "Обновить" : "Ещё раз") { act("обновить приложение") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.updating.isEmpty)
                }
            }
            LabeledContent("Служба", value: model.sema.isEmpty ? "—" : model.sema)
            LabeledContent("Агент", value: model.agent.isEmpty ? "—" : model.agent)
            if !model.agentNewer.isEmpty {
                HStack {
                    Label("Есть версия \(model.agentNewer)", systemImage: "arrow.down.circle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(model.updateErr.isEmpty ? "Обновить" : "Ещё раз") { act("обновить агента") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.updating.isEmpty)
                }
            }
            HStack {
                if !model.agentPage.isEmpty {
                    Button("Как обновлять агента — в Сёме") { act("настроить:" + model.agentPage) }
                        .buttonStyle(.link)
                }
                Spacer()
                Button("Проверить сейчас") { act("проверить обновления") }
                    .disabled(!model.updating.isEmpty)
            }
            // нажатие всегда видно: ход, итог или ошибка — молчание после
            // кнопки выглядит как сломанная кнопка
            if !model.updating.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.updating).foregroundStyle(.secondary).font(.callout)
                }
            }
            if !model.updateErr.isEmpty {
                Text(model.updateErr).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            } else if !model.updateNote.isEmpty && model.updating.isEmpty {
                Text(model.updateNote).foregroundStyle(.secondary).font(.callout)
            }
        } header: {
            Text("Версии")
        } footer: {
            Text("Выпуски берутся с GitHub. UI — это приложение: оно ставится само, пока включено «Обновлять само»; без него — показывает новую версию и ждёт кнопки. Служба — Сёма на сервере, обновляется там сама. Как обновляется агент («по кнопке» или «сам»), выбирают на его экране в Сёме.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

final class Desk: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let model = Model()
    let journal = Journal()
    let addForm = AddForm()
    var onboarded = false // окно подключения само открывалось
    var settings: NSWindow?
    var journalWindow: NSWindow?
    var follow = true
    var timer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory) // не в Dock
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            self.checkNotifications()
        }
        draw()
        // первым делом — кто мы: агент пишет версию в журнал и по
        // номеру протокола решает, понимаем ли мы друг друга
        say(["вид": "привет", "версия": appVersion, "протокол": protocolVersion])
        listen()
        if let path = ProcessInfo.processInfo.environment["SEMA_DESK_SNAPSHOT"], !path.isEmpty {
            snapshot(to: path)
        }
    }

    // snapshot — проверка без рук: окно настроек картинкой в файл и выход.
    // Состояние приходит обычной строкой по stdin, как от агента.
    func snapshot(to path: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let journal = ProcessInfo.processInfo.environment["SEMA_DESK_SNAPSHOT_WINDOW"] == "журнал"
            if journal { self.openJournal() } else { self.openSettings() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let view = (journal ? self.journalWindow : self.settings)?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: path))) != nil else { exit(1) }
                exit(0)
            }
        }
    }

    // ---- значок и меню ----

    private lazy var onlineIcon = menuIcon("SemaTemplate")
    private lazy var offlineIcon = menuIcon("SemaOfflineTemplate")

    private func menuIcon(_ name: String) -> NSImage? {
        let size = NSSize(width: 18, height: 18)
        let icon = NSImage(size: size)
        for (suffix, pixels) in [("", 18), ("@2x", 36)] {
            guard let url = Bundle.main.url(forResource: name + suffix, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let rep = NSBitmapImageRep(data: data),
                  rep.pixelsWide == pixels, rep.pixelsHigh == pixels else { continue }
            rep.size = size
            icon.addRepresentation(rep)
        }
        return icon.representations.isEmpty ? nil : icon
    }

    func draw() {
        guard let button = item.button else { return }
        let name = model.link ? "bubble.left.and.text.bubble.right" : "bubble.left.and.exclamationmark.bubble.right"
        let подпись = model.link ? "Сёма на связи" : "Связи с Сёмой нет"
        button.image = (model.link ? onlineIcon : offlineIcon)
            ?? NSImage(systemSymbolName: name, accessibilityDescription: подпись)
        button.image?.accessibilityDescription = подпись
        button.image?.isTemplate = true
        // сколько ждёт — прямо в строке меню: число, когда есть что читать, и
        // точка, когда всё разобрано. Так значок отвечает, не открывая меню
        button.title = model.waiting > 0 ? " \(model.waiting)" : " •"
        button.toolTip = подпись
        item.menu = menu()
    }

    func menu() -> NSMenu {
        let m = NSMenu()
        // одна строка про связь, а не две: «на связи с 14:36» — это и есть
        // ответ на вопрос, ради которого открывают меню
        if model.noSema {
            m.addItem(тихо("Ни одна Сёма не подключена"))
            m.addItem(пункт("Подключить Сёму…", #selector(openSettings)))
        } else if model.semas.count > 1 {
            // у каждой Сёмы своя строка: какая на связи, какая нет
            for s in model.semas {
                m.addItem(тихо("\(s.link ? "●" : "○") \(s.name) — \(s.linkLine)"))
            }
        } else {
            m.addItem(тихо(model.linkLine))
            if !model.err.isEmpty {
                m.addItem(тихо(model.err))
            }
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
        m.addItem(пункт("Журнал…", #selector(openJournal), key: "l"))
        m.addItem(.separator())
        m.addItem(тихо(model.versionsLine))
        if model.hasUpdate {
            m.addItem(пункт("Есть обновление…", #selector(openSettings)))
        }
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
    @objc func openLog() { openJournal() }

    // ---- окно журнала ----

    @objc func openJournal() {
        if journalWindow == nil {
            let follow = Binding(get: { self.follow }, set: { self.follow = $0; if $0 { self.journal.request() } })
            let filter = JournalFilter()
            let screen = JournalScreen(journal: journal, filter: filter)
            let view = JournalView(journal: journal, follow: follow, filter: filter, screen: screen) { [weak self] what in self?.act(what) }
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Журнал агента"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 960, height: 620))
            w.center()
            w.setFrameAutosaveName("SemaJournal")
            journalWindow = w
        }
        journal.request()
        // новое — раз в две секунды, пока окно открыто и включено «Следить»
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let self, self.journalWindow?.isVisible == true else { return }
                self.journal.checkStale()
                if self.follow { self.journal.request() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        journalWindow?.makeKeyAndOrderFront(nil)
    }

    // ---- окно настроек ----

    @objc func openSettings() {
        checkNotifications()
        if settings == nil {
            let view = SettingsView(model: model, form: addForm) { [weak self] what in self?.act(what) }
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .preferredContentSize
            let w = NSWindow(contentViewController: host)
            w.title = "Настройки"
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
        case "журнал": openJournal()
        case "файл журнала": say(["вид": "пункт", "что": "журнал"])
        case "само:да", "само:нет":
            say(["вид": "настройка", "приложение_само": what == "само:да"])
        case "обновить приложение", "обновить агента", "проверить обновления":
            model.updateErr = ""
            model.updateNote = ""
            say(["вид": "пункт", "что": what])
        case "подключить":
            model.adding = true
            model.addErr = ""
            say(["вид": "добавить сёму", "адрес": addForm.address.trimmingCharacters(in: .whitespaces),
                 "код": addForm.code.trimmingCharacters(in: .whitespaces),
                 "провод": addForm.link.trimmingCharacters(in: .whitespaces)])
        case "папка+":
            addFolder()
        case "уведомления", "настроить:macos:notifications":
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        default:
            // «настроить:<экран>» — экран Сёмы, где это чинится: открывает
            // агент, он знает адрес Сёмы
            if what.hasPrefix("настроить:") {
                say(["вид": "нажали", "экран": String(what.dropFirst("настроить:".count))])
            } else if let key = after(what, "открыть:") {
                say(["вид": "нажали", "экран": "ask", "сёма": key])
            } else if let key = after(what, "ждут:") {
                say(["вид": "нажали", "экран": "notifications", "сёма": key])
            } else if let key = after(what, "переподключиться:") {
                say(["вид": "пункт", "что": "переподключиться", "сёма": key])
            } else if let key = after(what, "агент:") {
                let name = model.semas.first { $0.id == key }?.agentName ?? ""
                say(["вид": "нажали", "экран": "settings:agents@" + name, "сёма": key])
            } else if let key = after(what, "убрать:") {
                askRemove(key)
            } else if let rest = after(what, "папка:") {
                let parts = rest.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    say(["вид": "папка", "путь": String(parts[0]), "сёма": String(parts[1])])
                }
            }
        }
    }

    func after(_ s: String, _ prefix: String) -> String? {
        s.hasPrefix(prefix) ? String(s.dropFirst(prefix.count)) : nil
    }

    // askRemove — «Убрать» спрашивает: провод погаснет, а вернуть Сёму
    // можно только новым кодом или переносом папки обратно.
    func askRemove(_ key: String) {
        let a = NSAlert()
        a.messageText = "Убрать Сёму \(key)?"
        a.informativeText = "Агент перестанет держать с ней связь, память папок этой Сёмы писаться не будет. Удостоверение не стирается — оно уедет в ~/.sema-agent/semas-removed. Отозвать агента можно на экране «Агенты» в самой Сёме."
        a.addButton(withTitle: "Убрать")
        a.addButton(withTitle: "Отмена")
        a.alertStyle = .warning
        if a.runModal() == .alertFirstButtonReturn {
            say(["вид": "убрать сёму", "ключ": key])
        }
    }

    // addFolder — выбрать папку и отдать её второй Сёме; поменять Сёму
    // можно списком в строке папки.
    func addFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Выбрать"
        p.message = "Папка репозитория, память которой пойдёт не в главную Сёму"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return }
        let key = model.extras.first?.id ?? ""
        say(["вид": "папка", "путь": url.path, "сёма": key])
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

    // ---- разговор с агентом ----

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
            // агент до 1.0.5 называл поле «житель»
            model.agent = (msg["агент"] ?? msg["житель"]) as? String ?? model.agent
            model.sema = msg["сёма_версия"] as? String ?? model.sema
            // агент до 1.0.5 настройки обновления не знает: приложение у него
            // обновляется само всегда
            model.appAuto = msg["приложение_само"] as? Bool ?? true
            model.appNewer = msg["приложение_новая"] as? String ?? ""
            model.agentNewer = msg["агент_новая"] as? String ?? ""
            model.agentPage = msg["агент_экран"] as? String ?? ""
            model.updateErr = msg["обновление_ошибка"] as? String ?? ""
            model.updating = msg["обновление_идёт"] as? String ?? ""
            model.updateNote = msg["обновление_итог"] as? String ?? ""
            if let rows = msg["сёмы"] as? [[String: Any]] {
                model.knowsSemas = true
                model.semas = rows.map(SemaRow.init)
            }
            if let rows = msg["папки"] as? [[String: Any]] {
                model.folders = rows.compactMap { r in
                    guard let path = r["путь"] as? String else { return nil }
                    return FolderRow(id: path, sema: r["сёма"] as? String ?? "")
                }
            }
            let add = msg["подключение"] as? [String: Any] ?? [:]
            model.adding = add["идёт"] as? Bool ?? false
            model.addErr = add["ошибка"] as? String ?? ""
            if let done = add["готово"] as? String, !done.isEmpty, done != model.addDone {
                model.addDone = done
                addForm.clear()
            }
            draw()
            // после установки Сём нет: окно подключения открывается само,
            // один раз за запуск
            if model.noSema && !onboarded {
                onboarded = true
                openSettings()
            }
        case "уведомление":
            show(msg)
        case "журнал":
            journal.take(msg)
        default:
            break
        }
    }

    func show(_ msg: [String: Any]) {
        let id = msg["id"] as? Int ?? 0
        let sema = msg["сёма"] as? String ?? ""
        let content = UNMutableNotificationContent()
        content.title = msg["заголовок"] as? String ?? "Сёма"
        content.body = msg["текст"] as? String ?? ""
        content.userInfo = ["экран": msg["экран"] as? String ?? "notifications", "сёма": sema]
        if (msg["уровень"] as? String) == "alert" { content.sound = .default }
        // имя уведомления — Сёма и номер записи у неё: «id» агент
        // нумерует заново после перезапуска, и одинаковое имя заменило бы
        // прежнее уведомление в Центре уведомлений
        let record = msg["запись"] as? Int ?? id
        let name = sema.isEmpty ? "sema-\(record)" : "sema-\(sema)-\(record)"
        let req = UNNotificationRequest(identifier: name, content: content, trigger: nil)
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
        let info = response.notification.request.content.userInfo
        let screen = info["экран"] as? String ?? "notifications"
        say(["вид": "нажали", "экран": screen, "сёма": info["сёма"] as? String ?? ""])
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
