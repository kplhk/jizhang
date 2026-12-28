import SwiftUI

@main
struct JiZhangApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct Entry: Identifiable, Codable {
    var id = UUID()
    var amount: Double
    var isIncome: Bool
    var category: String
    var date: Date
    var merchant: String
    var note: String
    var payment: String
}

@MainActor
final class Store: ObservableObject {
    @Published var entries: [Entry] = [] { didSet { save() } }
    private let key = "entries_v1"
    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = decoded
        }
    }
    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

let expenseCategories = ["餐饮", "交通", "购物", "住房", "娱乐", "医疗", "学习", "其他"]
let incomeCategories = ["工资", "红包", "兼职", "理财", "其他"]
let payments = ["微信", "支付宝", "银行卡", "现金", "其他"]

struct ContentView: View {
    @StateObject private var store = Store()
    @State private var showingAdd = false
    @State private var month = Date()

    private var monthEntries: [Entry] {
        store.entries.filter {
            Calendar.current.isDate($0.date, equalTo: month, toGranularity: .month)
        }.sorted { $0.date > $1.date }
    }
    private var expense: Double { monthEntries.filter { !$0.isIncome }.reduce(0) { $0 + $1.amount } }
    private var income: Double { monthEntries.filter { $0.isIncome }.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack {
            ZStack {
                Image("Background").resizable().scaledToFill().ignoresSafeArea()
                Color.gray.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 16) {
                    summaryCard
                    List {
                        ForEach(monthEntries) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.merchant.isEmpty ? entry.category : entry.merchant).font(.headline)
                                    Text("\(entry.category) · \(entry.payment) · \(entry.date.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if !entry.note.isEmpty {
                                        Text(entry.note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("\(entry.isIncome ? "+" : "-")¥\(entry.amount, specifier: "%.2f")")
                                    .font(.headline)
                                    .foregroundStyle(entry.isIncome ? .green : .primary)
                            }
                            .listRowBackground(Color.white.opacity(0.35))
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { monthEntries[$0].id }
                            withAnimation { store.entries.removeAll { ids.contains($0.id) } }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
                .padding()
            }
            .navigationTitle("记账")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack {
                        Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }
                        Button { showingAdd = true } label: { Image(systemName: "plus.circle.fill") }
                    }
                }
            }
            .sheet(isPresented: $showingAdd) { AddView(store: store) }
        }
    }

    private var summaryCard: some View {
        VStack(spacing: 6) {
            Text(month.formatted(.dateTime.year().month())).font(.subheadline).foregroundStyle(.secondary)
            Text("结余 ¥\(income - expense, specifier: "%.2f")").font(.largeTitle.bold())
            HStack {
                Text("支出 ¥\(expense, specifier: "%.2f")")
                Spacer()
                Text("收入 ¥\(income, specifier: "%.2f")")
            }.font(.subheadline)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.5), lineWidth: 1))
    }

    private func shiftMonth(_ value: Int) {
        if let d = Calendar.current.date(byAdding: .month, value: value, to: month) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { month = d }
        }
    }
}

struct AddView: View {
    @ObservedObject var store: Store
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
                TextField("商户（可选）", text: $merchant)
                TextField("备注（可选）", text: $note)
                Picker("支付方式", selection: $payment) {
                    ForEach(payments, id: \.self) { Text($0) }
                }
            }
            .navigationTitle("记一笔")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let amount = Double(amountText), amount > 0 else { return }
                        store.entries.append(Entry(amount: amount, isIncome: isIncome,
                            category: category, date: date, merchant: merchant,
                            note: note, payment: payment))
                        dismiss()
                    }
                }
            }
            .onChange(of: isIncome) { _, newValue in
                category = newValue ? "工资" : "餐饮"
            }
        }
        .presentationDetents([.medium, .large])
    }
}
