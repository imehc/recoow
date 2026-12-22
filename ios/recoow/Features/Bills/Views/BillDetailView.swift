import SwiftUI
import UIKit

struct BillDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: BillsViewModel
    @State private var billForEditing: BillRecord?
    @State private var billPendingCopy: BillRecord?
    @State private var billPendingDeletion: BillRecord?
    @State private var billPendingRefund: BillRecord?

    let billID: String
    let billImageTransition: Namespace.ID?
    let fallbackBill: BillRecord?

    init(
        viewModel: BillsViewModel,
        billID: String,
        billImageTransition: Namespace.ID?,
        fallbackBill: BillRecord? = nil
    ) {
        self.viewModel = viewModel
        self.billID = billID
        self.billImageTransition = billImageTransition
        self.fallbackBill = fallbackBill
    }

    var body: some View {
        Group {
            if let bill = resolvedBill {
                content(for: bill)
            } else {
                ContentUnavailableView("账单不存在", systemImage: "receipt")
            }
        }
        .navigationTitle("账单详情")
        .appNavigationStyle()
        .appSheet(item: $billForEditing) { bill in
            NavigationStack {
                BillFormView(bill: bill, viewModel: viewModel)
            }
        }
        .appSheet(item: $billPendingCopy) { bill in
            NavigationStack {
                BillFormView(bill: nil, viewModel: viewModel, prefillBill: bill)
            }
        }
        .appSheet(item: $billPendingRefund) { bill in
            RefundReasonSheet(bill: bill, viewModel: viewModel)
        }
        .task(id: billID) {
            await viewModel.loadBillIfNeeded(id: billID)
        }
    }

    private var resolvedBill: BillRecord? {
        if let bill = viewModel.bill(id: billID) {
            return bill
        }
        // viewModel 已完成全量观测但查不到该记录时，说明账单已被删除，不回退到快照。
        if viewModel.bills.isEmpty {
            return fallbackBill
        }
        return nil
    }

    @ViewBuilder
    private func content(for bill: BillRecord) -> some View {
        if bill.hasImage, let billImageTransition {
            form(for: bill)
                .navigationTransition(.zoom(sourceID: billID, in: billImageTransition))
        } else {
            form(for: bill)
        }
    }

    private func form(for bill: BillRecord) -> some View {
        List {
            if bill.hasImage {
                Section {
                    PhotoSquareImageView(imageReference: bill.imageReference, systemImage: "receipt.fill")
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                } header: {
                    MediaAssetSectionHeader(assetID: bill.imageAssetID)
                }
            }

            Section("金额") {
                if bill.quantity > 1 {
                    LabeledContent("数量", value: String(bill.quantity))
                    if bill.billType == .expense {
                        let exactOriginal = bill.originalUnitPriceCents.flatMap { BillPricing.total(unit: $0, quantity: bill.quantity) == bill.originalAmountCents ? $0 : nil }
                            ?? BillPricing.exactUnit(total: bill.originalAmountCents, quantity: bill.quantity)
                        if let exactOriginal {
                            LabeledContent("原单价", value: AppFormatters.money(cents: exactOriginal))
                        } else if let approxOriginal = BillPricing.approxUnit(total: bill.originalAmountCents, quantity: bill.quantity) {
                            LabeledContent("原单价", value: AppLocalization.format("约 %@/件", AppFormatters.money(cents: approxOriginal)))
                        }
                        let exactPaid = bill.unitPriceCents.flatMap { BillPricing.total(unit: $0, quantity: bill.quantity) == bill.finalAmountCents ? $0 : nil }
                            ?? BillPricing.exactUnit(total: bill.finalAmountCents, quantity: bill.quantity)
                        if let exactPaid {
                            LabeledContent("折后单价", value: AppFormatters.money(cents: exactPaid))
                        } else if let approxPaid = BillPricing.approxUnit(total: bill.finalAmountCents, quantity: bill.quantity) {
                            LabeledContent("折后单价", value: AppLocalization.format("约 %@/件", AppFormatters.money(cents: approxPaid)))
                        }
                    } else {
                        let exactUnit = (bill.originalUnitPriceCents ?? bill.unitPriceCents)
                            .flatMap { BillPricing.total(unit: $0, quantity: bill.quantity) == bill.finalAmountCents ? $0 : nil }
                            ?? BillPricing.exactUnit(total: bill.finalAmountCents, quantity: bill.quantity)
                        if let exactUnit {
                            LabeledContent("单价", value: AppFormatters.money(cents: exactUnit))
                        } else if let approxUnit = BillPricing.approxUnit(total: bill.finalAmountCents, quantity: bill.quantity) {
                            LabeledContent("单价", value: AppLocalization.format("约 %@/件", AppFormatters.money(cents: approxUnit)))
                        }
                    }
                }
                if bill.billType == .expense {
                    LabeledContent(bill.quantity > 1 ? "原价合计" : "原价", value: AppFormatters.money(cents: bill.originalAmountCents))
                    LabeledContent("优惠", value: AppFormatters.money(cents: bill.discountAmountCents))
                    LabeledContent(bill.quantity > 1 ? "实付合计" : "实付") {
                        amountText(cents: bill.finalAmountCents, voided: bill.isVoided)
                    }
                } else if bill.billType == .income {
                    LabeledContent(bill.quantity > 1 ? "金额合计" : "金额") {
                        amountText(cents: bill.finalAmountCents, voided: bill.isVoided)
                    }
                } else {
                    LabeledContent(bill.quantity > 1 ? "扣减合计" : "扣减") {
                        amountText(cents: bill.finalAmountCents, voided: bill.isVoided)
                    }
                }
            }

            Section("账单") {
                LabeledContent("标题", value: bill.title)
                LabeledContent("类型", value: bill.billType.localizedTitle)
                LabeledContent("日期", value: AppFormatters.dateTime(milliseconds: bill.occurredAt))

                if bill.billType == .income {
                    LabeledContent("收入类型", value: bill.billIncomeCategory.localizedTitle)
                    LabeledContent("收入渠道", value: bill.billPaymentMethod.localizedTitle)
                } else {
                    LabeledContent("分类", value: bill.billCategory.localizedTitle)
                    if bill.billType == .expense {
                        LabeledContent("支付方式", value: bill.billPaymentMethod.localizedTitle)
                    }
                }

                if let account = viewModel.storedValueAccount(id: bill.storedValueAccountID) {
                    LabeledContent(bill.billType == .storedValueUse ? "扣款账户" : "充值账户") {
                        HStack(spacing: 6) {
                            Image(systemName: account.accountKind.systemImage)
                                .foregroundStyle(.secondary)
                            Text(account.name)
                        }
                    }

                    LabeledContent("账户余额", value: AppFormatters.money(cents: account.balanceCents))
                }

                if bill.billType != .income, bill.billCategory == .utility,
                   let number = bill.utilityAccountNumber, !number.isEmpty {
                    BillUtilityAccountNumberRow(number: number)
                }

                if (bill.billType == .expense || bill.billType == .storedValueUse), bill.billCategory == .transport {
                    if let transportLines = bill.normalizedTransportLines {
                        LabeledContent("线路") {
                            Text(transportLines)
                                .multilineTextAlignment(.trailing)
                        }
                    }

                    if let startLocation = bill.normalizedStartLocation {
                        LabeledContent("起点", value: startLocation)
                    }

                    if let endLocation = bill.normalizedEndLocation {
                        LabeledContent("终点", value: endLocation)
                    }
                }

                if bill.isGroupBuy {
                    if let validUntil = bill.groupBuyValidUntil {
                        LabeledContent("有效期", value: AppFormatters.dateTime(milliseconds: validUntil))
                    }

                    LabeledContent("核销状态") {
                        if bill.billSettlementStatus == .redeemed {
                            BillStatusBadge(title: "已核销", systemImage: "checkmark.seal.fill", tint: .green)
                        } else {
                            BillStatusBadge(title: "未核销", systemImage: "checkmark.seal", tint: .secondary)
                        }
                    }

                    if let redeemedAt = bill.redeemedAt {
                        LabeledContent("核销时间", value: AppFormatters.dateTime(milliseconds: redeemedAt))
                    }
                }

                if bill.lifecycleState == .refunded {
                    LabeledContent("退款状态") {
                        BillStatusBadge(title: "已退款", systemImage: "arrow.uturn.backward.circle.fill", tint: .red)
                    }

                    if let reason = bill.refundReason, reason.isEmpty == false {
                        LabeledContent("退款原因", value: reason)
                    }
                }

                if let note = bill.note {
                    LabeledContent("备注", value: note)
                }
            }
        }
        .appGroupedListStyle()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if bill.isGroupBuy, bill.lifecycleState == .normal {
                    Button("核销", systemImage: "checkmark.seal") {
                        redeem(bill)
                    }
                }

                Menu {
                    Button("编辑", systemImage: "square.and.pencil") {
                        billForEditing = bill
                    }

                    Button("复制", systemImage: "doc.on.doc") {
                        duplicateBill(bill)
                    }

                    if bill.lifecycleState == .normal {
                        Button("退款", systemImage: "arrow.uturn.backward") {
                            billPendingRefund = bill
                        }
                    }

                    Divider()

                    Button("删除", systemImage: "trash") {
                        billPendingDeletion = bill
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
        .alert(
            billPendingDeletion.map { AppLocalization.format("删除“%@”？", $0.title) } ?? "",
            isPresented: .isPresent($billPendingDeletion),
            presenting: billPendingDeletion
        ) { bill in
            Button("删除", role: .destructive) {
                deleteBill(id: bill.id)
            }
            Button("取消", role: .cancel) {
                billPendingDeletion = nil
            }
        } message: { _ in
            Text(AppLocalization.string("删除后该记录会从历史中移除。"))
        }
    }

    // MARK: - 辅助方法

    private func duplicateBill(_ bill: BillRecord) {
        let draft = viewModel.makeDuplicateDraft(from: bill)
        billPendingCopy = draft
    }

    private func redeem(_ bill: BillRecord) {
        Task {
            await viewModel.redeem(bill)
        }
    }

    private func deleteBill(id: String) {
        billPendingDeletion = nil

        Task {
            await viewModel.deleteBill(id: id)
            dismiss()
        }
    }

    private func amountText(cents: Int64, voided: Bool) -> some View {
        Text(AppFormatters.money(cents: cents))
            .strikethrough(voided)
    }
}

private struct BillUtilityAccountNumberRow: View {
    let number: String

    var body: some View {
        CopyableValueRow(
            title: AppLocalization.string("缴费号码"),
            value: number,
            copyLabel: AppLocalization.string("复制缴费号码"),
            copiedLabel: AppLocalization.string("已复制缴费号码")
        )
    }
}

// MARK: - 退款原因弹层

struct RefundReasonSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bill: BillRecord
    let viewModel: BillsViewModel
    @State private var reason = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("退款原因") {
                    TextField("请输入退款原因（可选）", text: $reason, axis: .vertical)
                        .lineLimit(3...)
                }
            }
            .appFormStyle()
            .navigationTitle("退款")
            .appNavigationStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("确定", role: .destructive) {
                        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            await viewModel.refund(bill, reason: trimmed.isEmpty ? nil : trimmed)
                            dismiss()
                        }
                    }
                }
            }
        }
        .presentationDetents([.height(200)])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 状态标记

private struct BillStatusBadge: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
            Text(title)
        }
        .foregroundStyle(tint)
    }
}
