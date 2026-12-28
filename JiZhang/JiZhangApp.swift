import SwiftUI
import PhotosUI
import Vision
import AppIntents
import ActivityKit
import UIKit
import UniformTypeIdentifiers

// MARK: - App 入口

@main
struct JiZhangApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

// MARK: - 数据模型（兼容旧版 entries_v1：新字段都有默认值）

struct Entry: Identifiable, Codable, Equatable {
    var id = UUID()
    var amount: Double
    var isIncome: Bool
    var category: String
    var date: Date
    var merchant: String
    var note: String
    var payment: String
    var source: String = "手动"

    // 旧版数据没有 source 字段，合成解码会整批失败导致账目被清空，必须手动容错
    enum CodingKeys: String, CodingKey {
        case id, amount, isIncome, category, date, merchant, note, payment, source
    }
    init(id: UUID = UUID(), amount: Double, isIncome: Bool, category: String, date: Date,
         merchant: String, note: String, payment: String, source: String = "手动") {
        self.id = id; self.amount = amount; self.isIncome = isIncome; self.category = category
        self.date = date; self.merchant = merchant; self.note = note
        self.payment = payment; self.source = source
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        amount = try c.decode(Double.self, forKey: .amount)
        isIncome = try c.decode(Bool.self, forKey: .isIncome)
        category = try c.decode(String.self, forKey: .category)
        date = try c.decode(Date.self, forKey: .date)
        merchant = try c.decodeIfPresent(String.self, forKey: .merchant) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        payment = try c.decodeIfPresent(String.self, forKey: .payment) ?? "微信"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "手动"
    }
}

let expenseCategories = ["餐饮", "交通", "购物", "住房", "娱乐", "医疗", "学习", "其他"]
let incomeCategories = ["工资", "红包", "兼职", "理财", "其他"]
let paymentMethods = ["微信", "支付宝", "银行卡", "现金", "其他"]

// MARK: - 本地存储（UserDefaults，旧数据不丢失）

enum EntryStorage {
    static let key = "entries_v1"
    /// nil = 有数据但解码失败（绝不能当空账本覆盖回去）；[] = 确实没数据
    static func loadOptional() -> [Entry]? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }
    static func load() -> [Entry] { loadOptional() ?? [] }
    static func save(_ entries: [Entry]) {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
            UserDefaults.standard.synchronize()
        }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var entries: [Entry] = EntryStorage.load() {
        didSet { EntryStorage.save(entries) }
    }
    func reload() {
        // 解码失败时保留内存里的数据，不要把空数组写回去毁掉账本
        guard let loaded = EntryStorage.loadOptional() else { return }
        if loaded != entries { entries = loaded }
    }
    // 每次改动前先和磁盘对齐，避免覆盖快捷指令在后台写入的账
    func add(_ entry: Entry) {
        reload()
        if !entries.contains(where: { $0.id == entry.id }) { entries.append(entry) }
    }
    func update(_ entry: Entry) {
        reload()
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry }
    }
    func remove(id: UUID) {
        reload()
        entries.removeAll { $0.id == id }
    }
}

// MARK: - 工具

func numericDate(_ date: Date, _ format: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f.string(from: date)
}

func moneyText(_ value: Double, hidden: Bool) -> String {
    if hidden { return "¥••••" }
    return value < 0 ? String(format: "-¥%.2f", -value) : String(format: "¥%.2f", value)
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ x: CGFloat) -> Int { Int(min(max(x, 0), 1) * 255) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}

let presetColors: [(String, String)] = [
    ("石墨", "#3d3d3d"), ("蓝", "#007aff"), ("绿", "#34c759"), ("橙", "#ff9500"),
    ("粉", "#ff2d55"), ("紫", "#af52de"), ("红", "#ff3b30"), ("青", "#32ade6"),
    ("黄", "#ffcc00"), ("靛蓝", "#5856d6")
]

// MARK: - OCR 识别（离线 Vision）

struct OCRResult {
    var amount: Double?
    var merchant: String = ""
    var category: String = "其他"
    var payment: String = "微信"
    var isIncome: Bool = false
    var date: Date?
    var rawText: String = ""
}

enum OCRService {
    static func recognize(imageData: Data) async -> OCRResult {
        guard let image = UIImage(data: imageData), let cg = image.cgImage else {
            return OCRResult()
        }
        let lines: [String] = await withCheckedContinuation { cont in
            var resumed = false
            let lock = NSLock()
            func finish(_ value: [String]) {
                lock.lock(); defer { lock.unlock() }
                if !resumed { resumed = true; cont.resume(returning: value) }
            }
            let request = VNRecognizeTextRequest { req, _ in
                let obs = (req.results as? [VNRecognizedTextObservation]) ?? []
                finish(obs.compactMap { $0.topCandidates(1).first?.string })
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            // cgImage 不带方向信息，横拍的小票不传 orientation 会识别成横排乱码
            let orientation: CGImagePropertyOrientation
            switch image.imageOrientation {
            case .up: orientation = .up
            case .down: orientation = .down
            case .left: orientation = .left
            case .right: orientation = .right
            case .upMirrored: orientation = .upMirrored
            case .downMirrored: orientation = .downMirrored
            case .leftMirrored: orientation = .leftMirrored
            case .rightMirrored: orientation = .rightMirrored
            @unknown default: orientation = .up
            }
            let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do { try handler.perform([request]) } catch { finish([]) }
            }
        }
        return parse(lines: lines)
    }

    static func parse(lines rawLines: [String]) -> OCRResult {
        var result = OCRResult()
        // 全角数字/符号转半角，负号统一，OCR 常把 ¥ 认成 ￥ 或带空格
        let lines = rawLines.map { line -> String in
            var t = line.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? line
            t = t.replacingOccurrences(of: "−", with: "-")
                 .replacingOccurrences(of: "–", with: "-")
            return t.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        result.rawText = lines.joined(separator: "\n")
        let text = result.rawText

        // 金额：按行打分挑最像"实付金额"的，不再无脑取最大值
        // （余额、原价、优惠金额、日期 2026.12.28 都会比实付大）
        let excludeWords = ["余额", "可用", "原价", "优惠", "立减", "积分", "抵扣", "订单号", "交易单号", "商户单号"]
        let strongWords = ["实付", "实收", "付款金额", "支付金额", "收款金额", "到账金额", "消费金额", "金额"]
        var best: (score: Int, value: Double)?
        // ¥ 后可无小数（¥10）；纯小数要求前后不是数字/点，避免抓到日期和单号
        let patterns = ["[¥￥]\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)(?![0-9])",
                        "(?<![0-9.])([0-9][0-9,]*\\.[0-9]{2})(?![0-9.])"]
        for (pi, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for line in lines {
                if excludeWords.contains(where: { line.contains($0) }) { continue }
                let ns = line as NSString
                for m in regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
                where m.numberOfRanges > 1 {
                    let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
                    guard let v = Double(raw), v > 0, v < 1_000_000 else { continue }
                    var score = pi == 0 ? 2 : 0
                    if strongWords.contains(where: { line.contains($0) }) { score += 4 }
                    if line.contains("-¥") || line.contains("-￥") || line.contains("+¥") || line.contains("+￥") { score += 3 }
                    if best == nil || score > best!.score || (score == best!.score && v > best!.value) {
                        best = (score, v)
                    }
                }
            }
            if best != nil { break }
        }
        result.amount = best?.value

        // 交易日期：截图里有就用截图的，没有才用今天
        result.date = parseDate(text)

        // 支付方式与收支
        if text.contains("支付宝") { result.payment = "支付宝" }
        else if text.contains("微信") { result.payment = "微信" }
        else if text.contains("银行卡") || text.contains("信用卡") || text.contains("储蓄卡") { result.payment = "银行卡" }
        else if text.contains("现金") { result.payment = "现金" }
        let expenseWords = ["付款成功", "支付成功", "付款金额", "支付金额", "实付", "已支付", "支出", "消费金额", "扣款"]
        let incomeWords = ["收款成功", "已到账", "到账金额", "收到转账", "收款到账", "向你转账", "转账给你"]
        if text.contains("-¥") || text.contains("-￥") || expenseWords.contains(where: { text.contains($0) }) {
            result.isIncome = false
        } else if text.contains("+¥") || text.contains("+￥") || incomeWords.contains(where: { text.contains($0) }) {
            result.isIncome = true
        }

        // 分类关键词（去掉单字和"学院"这类会误伤的词）
        let keywordMap: [(String, [String])] = [
            ("餐饮", ["餐厅", "饭店", "咖啡", "奶茶", "外卖", "食堂", "美食", "面馆", "小吃", "星巴克", "瑞幸", "麦当劳", "肯德基", "火锅", "烧烤", "面包", "甜品"]),
            ("交通", ["地铁", "公交", "打车", "滴滴", "加油", "停车", "高铁", "机票", "火车", "共享单车"]),
            ("购物", ["超市", "便利店", "淘宝", "京东", "拼多多", "商场", "商店", "百货"]),
            ("住房", ["房租", "水电", "物业", "燃气", "电费", "水费"]),
            ("娱乐", ["电影", "游戏", "会员", "视频", "音乐", "KTV", "ktv"]),
            ("医疗", ["药店", "医院", "诊所", "药房"]),
            ("学习", ["书店", "课程", "文具", "打印", "学费"])
        ]
        for (cat, words) in keywordMap where words.contains(where: { text.contains($0) }) {
            result.category = cat
            break
        }
        if result.isIncome {
            if text.contains("工资") || text.contains("薪") { result.category = "工资" }
            else if text.contains("红包") { result.category = "红包" }
            else { result.category = "其他" }
        }

        result.merchant = parseMerchant(lines)
        return result
    }

    private static func parseDate(_ text: String) -> Date? {
        let patterns = ["(20[0-9]{2})[-/.年]([0-9]{1,2})[-/.月]([0-9]{1,2})日?",
                        "([0-9]{1,2})月([0-9]{1,2})日"]
        for (i, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            else { continue }
            let ns = text as NSString
            func num(_ idx: Int) -> Int { Int(ns.substring(with: m.range(at: idx))) ?? 0 }
            var comps = DateComponents()
            if i == 0 {
                comps.year = num(1); comps.month = num(2); comps.day = num(3)
            } else {
                comps.year = Calendar.current.component(.year, from: Date())
                comps.month = num(1); comps.day = num(2)
            }
            guard (1...12).contains(comps.month ?? 0), (1...31).contains(comps.day ?? 0),
                  let d = Calendar.current.date(from: comps),
                  Calendar.current.component(.month, from: d) == comps.month,
                  Calendar.current.component(.day, from: d) == comps.day else { continue }
            // 未来日期多半是抓错了（比如有效期），不用
            if d > Date().addingTimeInterval(86400) { continue }
            // 保留当前时分，避免账目排到当天最前面/最后面错位
            let now = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
            var merged = Calendar.current.dateComponents([.year, .month, .day], from: d)
            merged.hour = now.hour; merged.minute = now.minute; merged.second = now.second
            return Calendar.current.date(from: merged) ?? d
        }
        return nil
    }

    private static func parseMerchant(_ lines: [String]) -> String {
        // 先找"收款方/商家/对方"标签，取同行冒号后或下一行
        let labels = ["收款方", "商家名称", "商家", "对方", "付款给", "收款人"]
        for (i, line) in lines.enumerated() {
            for label in labels where line.contains(label) {
                if line.contains("单号") || line.contains("订单") { continue }
                let after = line.components(separatedBy: label).last ?? ""
                    .trimmingCharacters(in: CharacterSet(charactersIn: "：: 　"))
                if after.count >= 2, after.count <= 30, !after.contains("¥"),
                   after.range(of: "^[0-9:：./\\- ]+$", options: .regularExpression) == nil { return after }
                if i + 1 < lines.count {
                    let next = lines[i + 1]
                    if next.count >= 2, next.count <= 30, !next.contains("¥") { return next }
                }
            }
        }
        // 否则取第一行像店名的：排除时间、日期、金额、状态词、字段名
        let skipWords = ["支付成功", "付款成功", "交易成功", "微信支付", "支付宝", "¥", "￥",
                         "订单", "金额", "账单详情", "付款方式", "交易时间", "完成", "返回",
                         "零钱", "银行卡", "信用卡", "储蓄卡", "收款方", "付款方", "备注",
                         "已支付", "支付完成", "全部账单", "查找交易"]
        for line in lines {
            let t = line
            if t.count < 2 || t.count > 24 { continue }
            if skipWords.contains(where: { t.contains($0) }) { continue }
            if Double(t) != nil { continue }
            // 纯时间 22:15 / 纯日期 / 纯数字符号行不是商家
            if t.range(of: "^[0-9:：./\\- ]+$", options: .regularExpression) != nil { continue }
            if t.range(of: "^[0-9]{4}[-/]", options: .regularExpression) != nil { continue }
            return t
        }
        return ""
    }
}

// MARK: - 灵动岛 Live Activity

enum LiveActivityService {
    static func showAndWait(title: String, detail: String, isWarning: Bool = false) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = JiZhangAttributes.ContentState(title: title, detail: detail, isWarning: isWarning)
        for activity in Activity<JiZhangAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let activity = try? Activity.request(
            attributes: JiZhangAttributes(),
            content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
        )
        if let activity {
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    static func show(title: String, detail: String, isWarning: Bool = false) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = JiZhangAttributes.ContentState(title: title, detail: detail, isWarning: isWarning)
        Task {
            for activity in Activity<JiZhangAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            let activity = try? Activity.request(
                attributes: JiZhangAttributes(),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
            )
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await activity?.end(nil, dismissalPolicy: .immediate)
        }
    }
}

// MARK: - 快捷指令 App Intent（一键记账）

struct QuickRecordIntent: AppIntent {
    static var title: LocalizedStringResource = "一键记账"
    static var description = IntentDescription("传入付款截图，自动识别金额、商家、分类并记账")

    @Parameter(title: "付款截图",
               supportedTypeIdentifiers: ["public.image"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var image: IntentFile

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await OCRService.recognize(imageData: image.data)
        guard let amount = result.amount else {
            return .result(dialog: "没识别出金额，请打开记账手动记一笔")
        }
        var entries = EntryStorage.load()
        let duplicate = entries.contains {
            abs($0.amount - amount) < 0.01 && !result.merchant.isEmpty
                && $0.merchant == result.merchant && $0.isIncome == result.isIncome
                && Date().timeIntervalSince($0.date) < 120
        }
        if duplicate {
            return .result(dialog: "这笔刚刚已经记过了，没有重复记")
        }
        let entry = Entry(amount: amount, isIncome: result.isIncome, category: result.category,
                          date: result.date ?? Date(), merchant: result.merchant, note: "",
                          payment: result.payment, source: "一键记账")
        entries.append(entry)
        EntryStorage.save(entries)
        let hidden = UserDefaults.standard.bool(forKey: "amountsHidden")
        await LiveActivityService.showAndWait(title: "记好了",
                                 detail: "\(result.merchant.isEmpty ? result.category : result.merchant) \(moneyText(amount, hidden: hidden))")
        return .result(dialog: "记好了：\(result.category) \(moneyText(amount, hidden: false))")
    }
}

struct JiZhangShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickRecordIntent(),
                    phrases: ["用\(.applicationName)一键记账"],
                    shortTitle: "一键记账",
                    systemImageName: "bolt.fill")
    }
}

// MARK: - 外观设置

@MainActor
final class Appearance: ObservableObject {
    @AppStorage("buttonColorHex") var buttonColorHex: String = "#3d3d3d" { didSet { objectWillChange.send() } }
    @AppStorage("monthlyBudget") var monthlyBudget: Double = 0 { didSet { objectWillChange.send() } }
    @AppStorage("amountsHidden") var amountsHidden: Bool = false { didSet { objectWillChange.send() } }
    @AppStorage("autoRecord") var autoRecord: Bool = true { didSet { objectWillChange.send() } }
    @AppStorage("bgBlur") var bgBlur: Double = 0 { didSet { objectWillChange.send() } }
    @AppStorage("bgOverlay") var bgOverlay: Double = 0.30 { didSet { objectWillChange.send() } }
    @Published var backgroundVersion: Int = 0

    var buttonColor: Color { Color(hex: buttonColorHex) }

    var customBackgroundURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("background.jpg")
    }
    var customBackground: UIImage? {
        guard let data = try? Data(contentsOf: customBackgroundURL) else { return nil }
        return UIImage(data: data)
    }
    @discardableResult
    func setCustomBackground(_ data: Data) -> Bool {
        guard let img = UIImage(data: data) else { return false }
        // 缩到最长边 1600 再存，原图几十 MB 每次渲染解码会卡
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(img.size.width, img.size.height))
        let target = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: target).image { _ in
            img.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpg = resized.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try jpg.write(to: customBackgroundURL)
            backgroundVersion += 1
            return true
        } catch { return false }
    }
    func resetBackground() {
        try? FileManager.default.removeItem(at: customBackgroundURL)
        backgroundVersion += 1
    }
}

struct BackgroundView: View {
    @ObservedObject var appearance: Appearance
    // 缓存解码后的图，不要每次刷新界面都读文件解码
    @State private var cached: UIImage?
    var body: some View {
        ZStack {
            if let img = cached {
                Image(uiImage: img).resizable().scaledToFill()
                    .blur(radius: appearance.bgBlur)
            } else {
                Image("Background").resizable().scaledToFill()
                    .blur(radius: appearance.bgBlur)
            }
            Color.gray.opacity(appearance.bgOverlay)
        }
        .ignoresSafeArea()
        .onAppear { cached = appearance.customBackground }
        .onChange(of: appearance.backgroundVersion) { _, _ in
            cached = appearance.customBackground
        }
    }
}

/// 微信式液态玻璃按钮：全色半透明 + 毛玻璃 + 高光描边
struct GlassButtonStyle: ButtonStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(color.opacity(0.62))
                    Capsule().fill(
                        LinearGradient(colors: [.white.opacity(0.35), .clear],
                                       startPoint: .top, endPoint: .center))
                }
            )
            .overlay(Capsule().stroke(.white.opacity(0.55), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct GlassCard<Content: View>: View {
    var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .padding(18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.45), lineWidth: 1))
    }
}

// MARK: - 主界面

enum Page { case home, annual, categories }

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var appearance = Appearance()
    @State private var page: Page = .home
    @State private var drawerOpen = false
    @State private var month = Date()
    @State private var search = ""
    @State private var showingAdd = false
    @State private var editingEntry: Entry?
    @State private var pendingDraft: Entry?
    @State private var deletedEntry: Entry?
    @State private var showingCalendar = false
    @State private var showingBudget = false
    @State private var showingAppearance = false
    @State private var showingShortcutHelp = false
    enum PickerMode { case screenshot, photo, background }
    @State private var pickerMode: PickerMode = .screenshot
    @State private var pickerItem: PhotosPickerItem?
    @State private var showingPicker = false
    @State private var toast: String?
    @State private var categoryFilter: String?
    @Environment(\.scenePhase) private var scenePhase

    private var monthEntries: [Entry] {
        store.entries.filter {
            Calendar.current.isDate($0.date, equalTo: month, toGranularity: .month)
        }.sorted { $0.date > $1.date }
    }
    private var visibleEntries: [Entry] {
        monthEntries.filter { e in
            (categoryFilter == nil || e.category == categoryFilter)
                && (search.isEmpty || e.merchant.localizedCaseInsensitiveContains(search)
                    || e.note.localizedCaseInsensitiveContains(search)
                    || e.category.localizedCaseInsensitiveContains(search)
                    || e.payment.localizedCaseInsensitiveContains(search))
        }
    }
    private var expense: Double { monthEntries.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount } }
    private var income: Double { monthEntries.filter { $0.isIncome }.reduce(0) { $0 + $1.amount } }
    private var todayExpense: Double {
        store.entries.filter { !$0.isIncome && Calendar.current.isDateInToday($0.date) }
            .reduce(0) { $0 + $1.amount }
    }
    private var dailyAverage: Double {
        // 当月按已过天数，往月按整月天数，未来月不算日均
        let cal = Calendar.current
        if cal.isDate(month, equalTo: Date(), toGranularity: .month) {
            return expense / Double(max(cal.component(.day, from: Date()), 1))
        }
        if month > Date() { return 0 }
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        return expense / Double(days)
    }
    private var grouped: [(String, [Entry])] {
        Dictionary(grouping: visibleEntries) { numericDate($0.date, "yyyy-MM-dd") }
            .sorted { $0.key > $1.key }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            BackgroundView(appearance: appearance)
            VStack(spacing: 12) {
                topBar
                if page == .home { homeContent }
                else if page == .annual {
                    AnnualView(store: store, appearance: appearance)
                } else {
                    CategoryView(entries: monthEntries, appearance: appearance) { cat in
                        categoryFilter = cat
                        page = .home
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if drawerOpen {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = false } }
                drawer
                    .transition(.move(edge: .leading))
            }

            if let deleted = deletedEntry {
                VStack {
                    Spacer()
                    HStack {
                        Text("已删除 \(deleted.merchant.isEmpty ? deleted.category : deleted.merchant)")
                        Spacer()
                        Button("撤销") {
                            store.add(deleted)
                            deletedEntry = nil
                        }.bold()
                    }
                    .padding(14)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 1))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 84)
                }
            }
            if let toast {
                VStack {
                    Text(toast).font(.subheadline).bold()
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.black.opacity(0.8), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.top, 12)
                    Spacer()
                }
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.startLocation.x < 28, value.translation.width > 60 {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = true }
                    } else if drawerOpen, value.translation.width < -60 {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = false }
                    }
                }
        )
        .sheet(isPresented: $showingAdd) {
            EntryFormView(title: "记一笔", entry: nil, appearance: appearance) { store.add($0) }
        }
        .sheet(item: $editingEntry) { entry in
            EntryFormView(title: "编辑账单", entry: entry, appearance: appearance) { store.update($0) }
        }
        .sheet(item: $pendingDraft) { draft in
            EntryFormView(title: "待确认", entry: draft, appearance: appearance) { store.add($0) }
        }
        .sheet(isPresented: $showingCalendar) {
            CalendarSheet(month: $month).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingBudget) {
            BudgetSheet(appearance: appearance).presentationDetents([.medium])
        }
        .sheet(isPresented: $showingAppearance) {
            AppearanceSheet(appearance: appearance) {
                pickerMode = .background
                // 等外观弹窗关完再弹相册，同时弹会失败
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showingPicker = true }
            }
        }
        .sheet(isPresented: $showingShortcutHelp) {
            ShortcutHelpSheet(appearance: appearance)
        }
        .photosPicker(isPresented: $showingPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            switch pickerMode {
            case .screenshot: handlePicked(item, source: "一键记账")
            case .photo: handlePicked(item, source: "拍照记账")
            case .background:
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let ok = appearance.setCustomBackground(data)
                        showToast(ok ? "背景已更换" : "这张图读不了，换一张试试")
                    } else {
                        showToast("这张图读不了，换一张试试")
                    }
                }
            }
            pickerItem = nil
        }
        .onAppear { store.reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.reload() }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = true }
            } label: {
                Label("设置", systemImage: "gearshape.fill")
                    .font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(appearance.buttonColor.opacity(0.75), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 1))
            }
            Spacer()
            HStack(spacing: 14) {
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                Button { showingCalendar = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                        Text(numericDate(month, "yyyy-MM")).font(.headline).monospacedDigit()
                    }
                }
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(appearance.buttonColor.opacity(0.75), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 1))
        }
    }

    private var homeContent: some View {
        VStack(spacing: 12) {
            summaryCard
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜商户、备注、分类…", text: $search)
            }
            .padding(12)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.4), lineWidth: 1))

            if let categoryFilter {
                HStack {
                    Text("只看 \(categoryFilter)").font(.subheadline)
                    Button { self.categoryFilter = nil } label: { Image(systemName: "xmark.circle.fill") }
                    Spacer()
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if visibleEntries.isEmpty {
                        Text("这个月还没有账单\n点下面记一笔")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(grouped, id: \.0) { day, items in
                        HStack {
                            Text(day).font(.subheadline).bold().monospacedDigit()
                            Spacer()
                            let dayOut = items.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount }
                            let dayIn = items.filter { $0.isIncome }.reduce(0) { $0 + $1.amount }
                            Text(dayIn > 0
                                 ? "支出 \(moneyText(dayOut, hidden: appearance.amountsHidden)) · 收入 \(moneyText(dayIn, hidden: appearance.amountsHidden))"
                                 : "支出 \(moneyText(dayOut, hidden: appearance.amountsHidden))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        ForEach(items) { entry in
                            EntryRow(entry: entry, appearance: appearance,
                                     onTap: { editingEntry = entry },
                                     onDelete: { deleteWithUndo(entry) })
                        }
                    }
                }
                .padding(.bottom, 90)
            }

            HStack(spacing: 10) {
                Button { showingAdd = true } label: { Label("记一笔", systemImage: "plus") }
                    .buttonStyle(GlassButtonStyle(color: appearance.buttonColor))
                Button { pickerMode = .photo; showingPicker = true } label: { Label("拍照记账", systemImage: "camera.fill") }
                    .buttonStyle(GlassButtonStyle(color: appearance.buttonColor))
                Button { pickerMode = .screenshot; showingPicker = true } label: { Label("一键记账", systemImage: "bolt.fill") }
                    .buttonStyle(GlassButtonStyle(color: appearance.buttonColor))
            }
            .padding(.bottom, 8)
        }
    }

    private var summaryCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text(Calendar.current.isDate(month, equalTo: Date(), toGranularity: .month) ? "本月结余" : "\(numericDate(month, "yyyy-MM")) 结余").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button { appearance.amountsHidden.toggle() } label: {
                    Image(systemName: appearance.amountsHidden ? "eye.slash.fill" : "eye.fill")
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(appearance.buttonColor.opacity(0.8), in: Circle())
                }
            }
            Text(moneyText(income - expense, hidden: appearance.amountsHidden))
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                statItem("支出", expense)
                statItem("收入", income)
                statItem("今日支出", todayExpense)
                statItem("日均支出", dailyAverage)
            }
            Button { showingBudget = true } label: {
                HStack {
                    Label("月预算", systemImage: "target")
                    Spacer()
                    if appearance.monthlyBudget > 0 {
                        let left: Double = appearance.monthlyBudget - expense
                        let leftText: String = moneyText(abs(left), hidden: appearance.amountsHidden)
                        let budgetText: String = left >= 0 ? "还剩 " + leftText : "已超支 " + leftText
                        Text(budgetText)
                            .foregroundStyle(left >= 0 ? Color.primary : Color.red)
                    } else {
                        Text("设置每月上限 →").foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .padding(12)
                .background(appearance.buttonColor.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            if appearance.monthlyBudget > 0 {
                ProgressView(value: min(expense / appearance.monthlyBudget, 1))
                    .tint(expense > appearance.monthlyBudget ? .red : appearance.buttonColor)
            }
        }
        .padding(18)
        .background(Color(hex: "#2c2c2e").opacity(0.72), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.35), lineWidth: 1))
        .foregroundStyle(.white)
    }

    private func statItem(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(moneyText(value, hidden: appearance.amountsHidden))
                .font(.subheadline).bold().monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var drawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("设置").font(.title2).bold()
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = false }
                } label: {
                    Image(systemName: "xmark").foregroundStyle(.white)
                        .padding(9).background(appearance.buttonColor.opacity(0.8), in: Circle())
                }
            }
            .padding(.bottom, 8)

            drawerSection("账单")
            drawerRow("记账主页", "list.bullet.rectangle") { page = .home; closeDrawer() }
            drawerRow("年度账单", "chart.bar.fill") { page = .annual; closeDrawer() }
            drawerRow("分类统计", "chart.pie.fill") { page = .categories; closeDrawer() }

            drawerSection("一键记账")
            drawerRow("选付款截图", "bolt.fill") { closeDrawer(); pickerMode = .screenshot; showingPicker = true }
            drawerRow("快捷指令设置", "wand.and.stars") { closeDrawer(); showingShortcutHelp = true }
            HStack {
                Label("自动入账", systemImage: "checkmark.circle.fill")
                Spacer()
                Toggle("", isOn: $appearance.autoRecord).labelsHidden()
                    .tint(appearance.buttonColor)
            }
            .padding(12)
            .background(appearance.buttonColor.opacity(0.30), in: RoundedRectangle(cornerRadius: 14))

            drawerSection("外观")
            drawerRow("换背景照片", "photo.fill") { closeDrawer(); pickerMode = .background; showingPicker = true }
            drawerRow("按钮颜色", "paintpalette.fill") { closeDrawer(); showingAppearance = true }
            drawerRow("灵动岛适配", "capsule.fill") { closeDrawer(); showingAppearance = true }
            HStack {
                Label("隐藏金额", systemImage: "eye.slash.fill")
                Spacer()
                Toggle("", isOn: $appearance.amountsHidden).labelsHidden()
                    .tint(appearance.buttonColor)
            }
            .padding(12)
            .background(appearance.buttonColor.opacity(0.30), in: RoundedRectangle(cornerRadius: 14))

            Spacer()
        }
        .padding(18)
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .overlay(alignment: .trailing) {
            Rectangle().fill(.white.opacity(0.35)).frame(width: 1)
        }
    }

    private func drawerSection(_ title: String) -> some View {
        Text(title).font(.caption).bold().foregroundStyle(.secondary)
            .padding(.top, 12).padding(.bottom, 2)
    }
    private func drawerRow(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(appearance.buttonColor.opacity(0.30), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
    private func closeDrawer() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drawerOpen = false }
    }
    private func shiftMonth(_ value: Int) {
        if let d = Calendar.current.date(byAdding: .month, value: value, to: month) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { month = d }
        }
    }
    private func deleteWithUndo(_ entry: Entry) {
        store.remove(id: entry.id)
        deletedEntry = entry
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if deletedEntry?.id == entry.id { deletedEntry = nil }
        }
    }
    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == text { toast = nil }
        }
    }
    private func handlePicked(_ item: PhotosPickerItem?, source: String) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            let result = await OCRService.recognize(imageData: data)
            guard let amount = result.amount else {
                pendingDraft = Entry(amount: 0, isIncome: result.isIncome, category: result.category,
                                     date: result.date ?? Date(), merchant: result.merchant, note: "",
                                     payment: result.payment, source: source)
                showToast("没识别出金额，请核对")
                return
            }
            let duplicate = store.entries.contains {
                abs($0.amount - amount) < 0.01 && !result.merchant.isEmpty
                    && $0.merchant == result.merchant && $0.isIncome == result.isIncome
                    && Date().timeIntervalSince($0.date) < 120
            }
            if duplicate {
                showToast("这笔刚刚已经记过了")
                return
            }
            let entry = Entry(amount: amount, isIncome: result.isIncome, category: result.category,
                              date: result.date ?? Date(), merchant: result.merchant, note: "",
                              payment: result.payment, source: source)
            if appearance.autoRecord {
                store.add(entry)
                showToast("记好了 \(moneyText(amount, hidden: appearance.amountsHidden))")
                // 超支只看本月支出账；记好了和已超支只弹一个岛，别互相顶掉
                let sameMonth = Calendar.current.isDate(entry.date, equalTo: Date(), toGranularity: .month)
                let monthExpenseNow = store.entries
                    .filter { !$0.isIncome && Calendar.current.isDate($0.date, equalTo: Date(), toGranularity: .month) }
                    .reduce(0) { $0 + $1.amount }
                if !result.isIncome, sameMonth, appearance.monthlyBudget > 0,
                   monthExpenseNow > appearance.monthlyBudget {
                    LiveActivityService.show(title: "已超支",
                                             detail: "本月支出 \(moneyText(monthExpenseNow, hidden: appearance.amountsHidden))",
                                             isWarning: true)
                } else {
                    LiveActivityService.show(title: "记好了",
                                             detail: "\(result.merchant.isEmpty ? result.category : result.merchant) \(moneyText(amount, hidden: appearance.amountsHidden))")
                }
            } else {
                pendingDraft = entry
            }
        }
    }
}

struct EntryRow: View {
    var entry: Entry
    @ObservedObject var appearance: Appearance
    var onTap: () -> Void
    var onDelete: () -> Void
    @State private var offsetX: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 20).fill(.red)
                .frame(width: max(offsetX, 0))
            if offsetX > 44 {
                Label("删除", systemImage: "trash.fill")
                    .foregroundStyle(.white).bold()
                    .padding(.leading, 18)
            }
            HStack(spacing: 12) {
                Text(String(entry.category.prefix(1)))
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(appearance.buttonColor.opacity(0.85), in: Circle())
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.merchant.isEmpty ? entry.category : entry.merchant)
                        .font(.headline).lineLimit(1)
                    Text("\(entry.category) · \(entry.payment)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                let sign: String = entry.isIncome ? "+" : "-"
                let amountText: String = moneyText(entry.amount, hidden: appearance.amountsHidden)
                Text(sign + amountText)
                    .font(.headline).monospacedDigit()
                    .foregroundStyle(entry.isIncome ? Color.green : Color.primary)
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.4), lineWidth: 1))
            .offset(x: offsetX)
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { v in
                        // 只认横滑，竖滑是滚列表，别把账单行拖歪
                        if v.translation.width > 0,
                           abs(v.translation.width) > abs(v.translation.height) * 1.5 {
                            offsetX = min(v.translation.width, 160)
                        }
                    }
                    .onEnded { v in
                        if v.translation.width > 110,
                           abs(v.translation.width) > abs(v.translation.height) {
                            withAnimation(.easeOut(duration: 0.2)) { offsetX = 420 }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                onDelete()
                                offsetX = 0
                            }
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { offsetX = 0 }
                        }
                    }
            )
            .onTapGesture { if offsetX == 0 { onTap() } }
        }
        .onChange(of: entry.id) { _, _ in offsetX = 0 }
        .onAppear { offsetX = 0 }
    }
}

// MARK: - 表单与弹窗

struct EntryFormView: View {
    var title: String
    var entry: Entry?
    @ObservedObject var appearance: Appearance
    var onSave: (Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var isIncome = false
    @State private var category = "餐饮"
    @State private var date = Date()
    @State private var merchant = ""
    @State private var note = ""
    @State private var payment = "微信"

    var body: some View {
        NavigationStack {
            Form {
                Picker("类型", selection: $isIncome) {
                    Text("支出").tag(false)
                    Text("收入").tag(true)
                }.pickerStyle(.segmented)
                TextField("金额", text: $amountText).keyboardType(.decimalPad)
                Picker("分类", selection: $category) {
                    ForEach(isIncome ? incomeCategories : expenseCategories, id: \.self) { Text($0) }
                }
                DatePicker("日期", selection: $date, displayedComponents: .date)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                TextField("商户（可选）", text: $merchant)
                TextField("备注（可选）", text: $note)
                Picker("支付方式", selection: $payment) {
                    ForEach(paymentMethods, id: \.self) { Text($0) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleaned = amountText
                            .replacingOccurrences(of: "¥", with: "")
                            .replacingOccurrences(of: "￥", with: "")
                            .replacingOccurrences(of: ",", with: ".")
                            .trimmingCharacters(in: .whitespaces)
                        guard let amount = Double(cleaned), amount > 0, amount < 10_000_000 else { return }
                        var e = entry ?? Entry(amount: amount, isIncome: isIncome, category: category,
                                               date: date, merchant: merchant, note: note, payment: payment)
                        e.amount = amount; e.isIncome = isIncome; e.category = category
                        e.date = date; e.merchant = merchant; e.note = note; e.payment = payment
                        onSave(e)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let entry {
                    amountText = entry.amount > 0 ? String(format: "%.2f", entry.amount) : ""
                    isIncome = entry.isIncome
                    // 分类不在当前收支列表里（比如误判的收入+餐饮）时归到"其他"，别让选择器空白
                    let valid = entry.isIncome ? incomeCategories : expenseCategories
                    category = valid.contains(entry.category) ? entry.category : "其他"
                    date = entry.date
                    merchant = entry.merchant
                    note = entry.note
                    payment = entry.payment
                }
            }
            .onChange(of: isIncome) { _, newValue in
                let valid = newValue ? incomeCategories : expenseCategories
                if !valid.contains(category) { category = valid[0] }
            }
        }
        .tint(appearance.buttonColor)
        .presentationDetents([.medium, .large])
    }
}

struct CalendarSheet: View {
    @Binding var month: Date
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Date()
    var body: some View {
        NavigationStack {
            VStack {
                DatePicker("", selection: $picked, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    .padding()
                Spacer()
            }
            .navigationTitle("选择日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { month = picked; dismiss() }
                }
            }
            .onAppear { picked = month }
        }
    }
}

struct BudgetSheet: View {
    @ObservedObject var appearance: Appearance
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("每月预算上限（元）", text: $text).keyboardType(.decimalPad)
                Section {
                    ForEach([1000.0, 2000.0, 3000.0, 5000.0], id: \.self) { v in
                        Button("¥" + String(Int(v))) { text = String(Int(v)) }
                    }
                }
                if appearance.monthlyBudget > 0 {
                    Button("取消预算", role: .destructive) {
                        appearance.monthlyBudget = 0
                        dismiss()
                    }
                }
            }
            .navigationTitle("月预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let cleaned = text.replacingOccurrences(of: ",", with: ".")
                            .trimmingCharacters(in: .whitespaces)
                        if cleaned.isEmpty {
                            appearance.monthlyBudget = 0
                            dismiss()
                        } else if let v = Double(cleaned), v > 0 {
                            appearance.monthlyBudget = v
                            dismiss()
                        }
                        // 输入无效时不关弹窗，免得以为保存了
                    }
                }
            }
            .onAppear {
                if appearance.monthlyBudget > 0 {
                    let b = appearance.monthlyBudget
                    text = b == b.rounded() ? String(Int(b)) : String(format: "%.2f", b)
                }
            }
        }
        .tint(appearance.buttonColor)
    }
}

struct AppearanceSheet: View {
    @ObservedObject var appearance: Appearance
    var onPickBackground: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var customColor = Color.gray

    var body: some View {
        NavigationStack {
            Form {
                Section("按钮颜色") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 14) {
                        ForEach(presetColors, id: \.1) { name, hex in
                            VStack(spacing: 4) {
                                Circle().fill(Color(hex: hex)).frame(width: 44, height: 44)
                                    .overlay(Circle().stroke(.white, lineWidth: appearance.buttonColorHex == hex ? 3 : 0))
                                Text(name).font(.caption)
                            }
                            .onTapGesture { appearance.buttonColorHex = hex }
                        }
                    }
                    ColorPicker("自定义颜色", selection: $customColor)
                        .onChange(of: customColor) { _, c in appearance.buttonColorHex = c.hexString }
                    Button("恢复默认石墨色") { appearance.buttonColorHex = "#3d3d3d" }
                }
                Section("背景照片") {
                    Button("从相册换背景") { dismiss(); onPickBackground() }
                    HStack { Text("模糊"); Slider(value: $appearance.bgBlur, in: 0...20) }
                    HStack { Text("遮罩"); Slider(value: $appearance.bgOverlay, in: 0...0.7) }
                    Button("恢复默认背景") { appearance.resetBackground() }
                }
                Section("灵动岛") {
                    Text("一键记账成功、月预算超支时，灵动岛会显示结果。需要在 iPhone 设置里允许记账的实时活动。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("预览灵动岛") {
                        LiveActivityService.show(title: "记好了", detail: "餐饮 ¥12.00")
                    }
                }
                Section("金额") {
                    Toggle("隐藏金额", isOn: $appearance.amountsHidden)
                }
            }
            .navigationTitle("外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { customColor = appearance.buttonColor }
        }
        .tint(appearance.buttonColor)
    }
}

struct ShortcutHelpSheet: View {
    @ObservedObject var appearance: Appearance
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("一键添加") {
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                    Text("点上面按钮把「一键记账」加到快捷指令，再按下面步骤在它前面加「截屏」操作。")
                        .foregroundStyle(.secondary)
                }
                Section("付完款按一下，账就记好了") {
                    Text("1. 打开「快捷指令」App，新建快捷指令")
                    Text("2. 添加操作「截取屏幕快照」")
                    Text("3. 添加操作「一键记账」（记账 App 提供），把上一步的屏幕快照传给它")
                    Text("4. 命名为「一键记账」，保存")
                    Text("5. 绑定触发：设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 → 选这个快捷指令；或绑到操作按钮 / 锁屏控件")
                    Text("以后付完款敲两下手机背面，自动截图识别入账，灵动岛显示结果")
                }
                Section("说明") {
                    Text("识别在手机本地离线完成（Vision 文字识别），不联网。同金额同商家 10 分钟内不会重复记。识别不清时打开记账手动补一笔。")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("快捷指令设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .tint(appearance.buttonColor)
    }
}

// MARK: - 年度账单

struct AnnualView: View {
    @ObservedObject var store: Store
    @ObservedObject var appearance: Appearance
    @State private var year = Calendar.current.component(.year, from: Date())

    private var yearEntries: [Entry] {
        store.entries.filter { Calendar.current.component(.year, from: $0.date) == year }
    }
    private var expense: Double { yearEntries.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount } }
    private var income: Double { yearEntries.filter { $0.isIncome }.reduce(0) { $0 + $1.amount } }
    private func monthExpense(_ m: Int) -> Double {
        yearEntries.filter { !$0.isIncome && Calendar.current.component(.month, from: $0.date) == m }
            .reduce(0) { $0 + $1.amount }
    }
    private var maxMonth: Double { max((1...12).map(monthExpense).max() ?? 0, 1) }
    private var categoryTotals: [(String, Double)] {
        Dictionary(grouping: yearEntries.filter { !$0.isIncome }, by: { $0.category })
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.1 > $1.1 }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                GlassCard {
                    VStack(spacing: 10) {
                        HStack {
                            Button { year -= 1 } label: { Image(systemName: "chevron.left") }
                            Spacer()
                            Text(String(year) + " 年度账单").font(.headline).monospacedDigit()
                            Spacer()
                            Button { year += 1 } label: { Image(systemName: "chevron.right") }
                        }
                        Text(moneyText(income - expense, hidden: appearance.amountsHidden))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                        HStack {
                            Text("总支出 \(moneyText(expense, hidden: appearance.amountsHidden))")
                            Spacer()
                            Text("总收入 \(moneyText(income, hidden: appearance.amountsHidden))")
                        }
                        .font(.subheadline)
                    }
                }
                GlassCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("每月支出").font(.headline)
                        ForEach(1...12, id: \.self) { m in
                            HStack(spacing: 10) {
                                Text(String(format: "%02d", m))
                                    .font(.caption).monospacedDigit().frame(width: 24, alignment: .leading)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(appearance.buttonColor.opacity(0.8))
                                        .frame(width: geo.size.width * monthExpense(m) / maxMonth)
                                }
                                .frame(height: 10)
                                Text(moneyText(monthExpense(m), hidden: appearance.amountsHidden))
                                    .font(.caption).monospacedDigit().frame(width: 84, alignment: .trailing)
                            }
                        }
                    }
                }
                if !categoryTotals.isEmpty {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("分类排行").font(.headline)
                            ForEach(categoryTotals, id: \.0) { item in
                                HStack {
                                    Text(item.0)
                                    Spacer()
                                    Text(moneyText(item.1, hidden: appearance.amountsHidden))
                                        .monospacedDigit()
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
    }
}

// MARK: - 分类统计

struct CategoryView: View {
    var entries: [Entry]
    @ObservedObject var appearance: Appearance
    var onSelect: (String) -> Void
    @State private var showIncome = false

    private var totals: [(String, Double)] {
        Dictionary(grouping: entries.filter { $0.isIncome == showIncome }, by: { $0.category })
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.1 > $1.1 }
    }
    private var sum: Double { totals.reduce(0) { $0 + $1.1 } }

    var body: some View {
        ScrollView {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("分类统计").font(.headline)
                        Spacer()
                        Picker("", selection: $showIncome) {
                            Text("支出").tag(false)
                            Text("收入").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 140)
                    }
                    if totals.isEmpty {
                        Text("这个月还没有数据").foregroundStyle(.secondary)
                    }
                    ForEach(totals, id: \.0) { item in
                        Button { onSelect(item.0) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.0)
                                    Spacer()
                                    Text("\(moneyText(item.1, hidden: appearance.amountsHidden)) · \(sum > 0 ? Int(item.1 / sum * 100) : 0)%")
                                        .monospacedDigit()
                                }
                                .font(.subheadline)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(appearance.buttonColor.opacity(0.8))
                                        .frame(width: geo.size.width * (sum > 0 ? item.1 / sum : 0))
                                }
                                .frame(height: 8)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Text("点某个分类，回主页只看那个分类")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 24)
        }
    }
}
