import SwiftUI

struct StatisticsBillDetailSheet: View {
    struct Context: Identifiable {
        let id = UUID()
        let titleKey: String
        let metric: StatisticsBillMetric
        /// 与统计页卡片同口径的合计；`.count` 页面展示五项汇总，不使用它。
        let metricTotalCents: Int64
        /// 周期全量账单，已按发生时间倒序。
        let periodBills: [BillRecord]
        /// 列表展示子集，构造时预先筛选，避免每次重绘重复过滤。
        let bills: [BillRecord]
        // 五项概览仅在「账单数量」详情页展示，且始终基于周期全量，不随指标筛选变化。
        let expenseTotalCents: Int64
        let incomeTotalCents: Int64
        let discountCents: Int64
        let storedValueUseCents: Int64

        init(
            titleKey: String,
            metric: StatisticsBillMetric,
            metricTotalCents: Int64,
            periodBills: [BillRecord]
        ) {
            self.titleKey = titleKey
            self.metric = metric
            self.metricTotalCents = metricTotalCents
            self.periodBills = periodBills
            self.bills = metric.bills(from: periodBills)

            var expense: Int64 = 0
            var income: Int64 = 0
            var discount: Int64 = 0
            var storedValueUse: Int64 = 0
            for bill in periodBills {
                switch bill.billType {
                case .expense:
                    expense += bill.countedAmountCents
                    discount += bill.countedDiscountCents
                case .income:
                    income += bill.countedAmountCents
                case .storedValueUse:
                    storedValueUse += bill.countedAmountCents
                }
            }
            self.expenseTotalCents = expense
            self.incomeTotalCents = income
            self.discountCents = discount
            self.storedValueUseCents = storedValueUse
        }
    }

    @Environment(\.dismiss) private var dismiss
    let viewModel: BillsViewModel
    @State private var sortOption: StatisticsBillSortOption = .date
    @State private var displayedBills: [BillRecord]

    let context: Context

    init(viewModel: BillsViewModel, context: Context) {
        self.viewModel = viewModel
        self.context = context
        _displayedBills = State(initialValue: context.bills)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("概览") {
                    if context.metric == .count {
                        LabeledContent("账单数量", value: AppLocalization.format("%d 条", context.periodBills.count))
                        LabeledContent("支出", value: AppFormatters.money(cents: context.expenseTotalCents))
                        LabeledContent("收入", value: AppFormatters.money(cents: context.incomeTotalCents))
                        LabeledContent("优惠", value: AppFormatters.money(cents: context.discountCents))
                        LabeledContent("储值消费", value: AppFormatters.money(cents: context.storedValueUseCents))
                    } else {
                        LabeledContent(
                            context.metric.localizedTitle,
                            value: AppFormatters.money(cents: context.metricTotalCents)
                        )
                    }
                }

                if displayedBills.isEmpty {
                    ContentUnavailableView(
                        context.periodBills.isEmpty
                            ? AppLocalization.string("暂无账单统计")
                            : AppLocalization.string("暂无匹配记录"),
                        systemImage: "receipt"
                    )
                } else {
                    Section {
                        ForEach(displayedBills) { bill in
                            NavigationLink(value: BillRoute(id: bill.id)) {
                                // Sheet 内嵌套 NavigationStack 时，zoom 转场会与 presentationDetents 争抢几何坐标，
                                // 导致转场掉帧和返回后列表滚动位置错乱；这里改用原生 push/pop。
                                BillRow(bill: bill)
                            }
                        }
                    } header: {
                        HStack(spacing: 8) {
                            Text(context.metric.localizedListSectionTitle)

                            Spacer(minLength: 12)

                            Menu {
                                Picker("排序", selection: $sortOption) {
                                    ForEach(StatisticsBillSortOption.allCases) { option in
                                        Label(option.titleKey, systemImage: option.systemImage).tag(option)
                                    }
                                }
                            } label: {
                                MetadataItemView(
                                    title: sortOption.localizedTitle,
                                    systemImage: sortOption.systemImage
                                )
                                    .font(AppDesign.metadataFont)
                                    .foregroundStyle(
                                        sortOption == .date
                                            ? AppPalette.secondaryInk
                                            : AppPalette.accent
                                    )
                                    .padding(.vertical, 8)
                                    .contentShape(.rect)
                            }
                            .accessibilityLabel(
                                AppLocalization.string("排序") + " " + sortOption.localizedTitle
                            )
                        }
                        .textCase(nil)
                    }
                }
            }
            .appGroupedListStyle()
            .navigationTitle(AppLocalization.string(context.titleKey))
            .appNavigationStyle()
            .navigationDestination(for: BillRoute.self) { route in
                BillDetailView(
                    viewModel: viewModel,
                    billID: route.id,
                    billImageTransition: nil,
                    fallbackBill: context.bills.first { $0.id == route.id }
                )
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成", action: dismiss.callAsFunction)
                }
            }
            .onChange(of: sortOption) { _, nextSort in
                displayedBills = nextSort.applying(to: context.bills, amount: context.metric.amountCents(of:))
            }
            .task(id: context.id) {
                viewModel.startObserving()
            }
        }
        .presentationDetents([.medium, .large])
    }
}
