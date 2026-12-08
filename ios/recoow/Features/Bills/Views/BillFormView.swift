import SwiftUI

struct BillFormView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var originalAmountText: String
    @State private var discountAmountText: String
    @State private var discountRateText: String
    @State private var finalAmountText: String
    @State private var quantityText: String
    @State private var pricingMode: BillPricingMode
    @State private var pricingChanged = false
    @State private var billType: BillType
    @State private var category: BillCategory
    @State private var incomeCategory: BillIncomeCategory
    @State private var paymentMethod: BillPaymentMethod
    @State private var isStoredValueRecharge: Bool
    @State private var selectedStoredValueAccountID: String?
    @State private var startLocation: String
    @State private var endLocation: String
    @State private var transportLines: String
    @State private var utilityAccountNumber: String
    @State private var note: String
    @State private var occurredDate: Date
    @State private var groupBuyValidUntil: Date
    @State private var hasGroupBuyValidUntil: Bool
    @State private var imageData: Data?
    @State private var imageAssetID: String?
    @State private var isUpdatingAmountFields = false
    @State private var amountCompanionField: String?
    @State private var showsStoredValueAccountForm = false
    @State private var photoInputCoordinator = EditablePhotoInputCoordinator()
    @FocusState private var focusedField: String?

    let bill: BillRecord?
    let viewModel: BillsViewModel
    private let initialPricing: BillRecord?

    init(bill: BillRecord?, viewModel: BillsViewModel, prefillBill: BillRecord? = nil) {
        self.bill = bill
        self.viewModel = viewModel

        let initialBill = bill ?? prefillBill
        initialPricing = initialBill
        _title = State(initialValue: initialBill?.title ?? "")
        _originalAmountText = State(initialValue: initialBill.map { AppFormatters.amountInput(cents: $0.originalUnitPriceCents ?? $0.originalAmountCents / max(1, $0.quantity)) } ?? "")
        _discountAmountText = State(initialValue: Self.discountAmountInput(for: initialBill))
        _discountRateText = State(initialValue: Self.discountRateInput(for: initialBill))
        _finalAmountText = State(initialValue: initialBill.map { AppFormatters.amountInput(cents: Self.initialFinal($0)) } ?? "")
        _quantityText = State(initialValue: String(initialBill?.quantity ?? 1))
        _pricingMode = State(initialValue: initialBill.flatMap { BillPricingMode(rawValue: $0.pricingMode) } ?? .totalDiscount)
        _billType = State(initialValue: initialBill?.billType ?? .expense)
        _category = State(initialValue: initialBill?.billCategory ?? .dining)
        _incomeCategory = State(initialValue: initialBill?.billIncomeCategory ?? .salary)
        _paymentMethod = State(initialValue: initialBill?.billPaymentMethod ?? .wechat)
        _isStoredValueRecharge = State(initialValue: initialBill?.billType == .expense && initialBill?.storedValueAccountID != nil)
        _selectedStoredValueAccountID = State(initialValue: initialBill?.storedValueAccountID)
        _startLocation = State(initialValue: initialBill?.startLocation ?? "")
        _endLocation = State(initialValue: initialBill?.endLocation ?? "")
        _transportLines = State(initialValue: initialBill?.transportLines ?? "")
        _utilityAccountNumber = State(initialValue: initialBill?.utilityAccountNumber ?? "")
        _note = State(initialValue: initialBill?.note ?? "")
        _occurredDate = State(initialValue: initialBill?.occurredDate ?? Date())
        _groupBuyValidUntil = State(initialValue: initialBill?.groupBuyValidUntilDate ?? Date())
        _hasGroupBuyValidUntil = State(initialValue: initialBill?.groupBuyValidUntilDate != nil)
        _imageData = State(initialValue: initialBill?.imageData)
        _imageAssetID = State(initialValue: initialBill?.imageAssetID)
        _amountCompanionField = State(initialValue: initialBill == nil ? "discountAmount" : "finalAmount")
    }

    var body: some View {
        Form {
            Section("基础信息") {
                Picker("类型", selection: $billType) {
                    ForEach(BillType.allCases) { type in
                        Label(type.titleKey, systemImage: type.systemImage)
                            .tag(type)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("标题") {
                    TextField("请输入标题", text: $title)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: "title")
                }

                DatePicker(
                    "日期",
                    selection: $occurredDate,
                    displayedComponents: [.date, .hourAndMinute]
                )
            }

            Section("金额") {
                if billType == .expense {
                    Picker("优惠方式", selection: Binding(get: { pricingMode }, set: changePricingMode)) {
                        Text("整单优惠").tag(BillPricingMode.totalDiscount)
                        Text("优惠后单价").tag(BillPricingMode.unitPrice)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("bill_pricing_mode")
                }

                LabeledContent("数量") {
                    TextField("数量", text: $quantityText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: "quantity")
                        .accessibilityIdentifier("bill_quantity")
                }
                if quantity == nil {
                    FormFeedbackView(message: AppLocalization.string("请输入大于 0 的整数数量"), systemImage: "exclamationmark.circle", color: AppPalette.red)
                }
                if billType == .expense {
                    LabeledContent(isMultiple ? "原单价" : "原价") {
                        TextField("请输入原价", text: $originalAmountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: "originalAmount")
                    }
                    discountInputRow
                    if amountCompanionField == "discountRate", !discountRateText.isEmpty, discountRateFraction == nil {
                        FormFeedbackView(message: AppLocalization.string("请输入 0～10 之间的折扣。"),
                                         systemImage: "exclamationmark.circle", color: AppPalette.red)
                    }
                }

                if billType != .expense || pricingMode == .unitPrice {
                    LabeledContent(amountInputTitle) {
                        TextField(amountInputPlaceholder, text: $finalAmountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: "finalAmount")
                    }
                }
                if isMultiple, billType == .expense, let original = originalTotalCents {
                    LabeledContent("原价合计", value: AppFormatters.money(cents: original))
                }
                if billType == .expense {
                    LabeledContent(isMultiple ? "实付合计" : "实付") {
                        TextField("实付合计", text: Binding(
                            get: { pricingMode == .totalDiscount ? finalAmountText : normalizedAmountValues.map { AppFormatters.amountInput(cents: $0.final) } ?? "" },
                            set: { text in
                                pricingChanged = true
                                pricingMode = .totalDiscount
                                finalAmountText = text
                                amountCompanionField = "finalAmount"
                                syncAmountsFromFinalAmount()
                            }
                        ))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: "finalTotal")
                        .accessibilityIdentifier("bill_final_total")
                    }
                    if pricingMode == .unitPrice {
                        BillPricingHint(message: AppLocalization.string("修改实付将切换为整单优惠；无法整除到分时，请填写优惠后单价。"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if isMultiple, billType != .expense, let total = normalizedAmountValues?.final {
                    LabeledContent(billType == .income ? "金额合计" : "扣减合计", value: AppFormatters.money(cents: total))
                }
                if normalizedAmountValues == nil, quantity != nil, !finalAmountText.isEmpty {
                    Text("请检查金额，实付合计不能超过原价合计，数量与单价乘积不能超出范围。")
                        .font(.footnote)
                        .foregroundStyle(AppPalette.red)
                }
            }

            Section("分类") {
                if billType == .income {
                    Picker("收入类型", selection: $incomeCategory) {
                        ForEach(BillIncomeCategory.allCases) { category in
                            Label(category.titleKey, systemImage: category.systemImage)
                                .tag(category)
                        }
                    }
                } else {
                    Picker("分类", selection: $category) {
                        ForEach(BillCategory.allCases) { category in
                            Label(category.titleKey, systemImage: category.systemImage)
                            .tag(category)
                        }
                    }
                }

                if billType != .storedValueUse {
                    Picker(billType == .expense ? "支付方式" : "收入渠道", selection: $paymentMethod) {
                        ForEach(BillPaymentMethod.allCases) { method in
                            Label(method.titleKey, systemImage: method.systemImage)
                                .tag(method)
                        }
                    }
                }

                if showsUtilityFields {
                    LabeledContent("缴费号码") {
                        TextField("请输入缴费号码", text: $utilityAccountNumber, axis: .vertical)
                            .lineLimit(1...3)
                            .keyboardType(.asciiCapable)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: "utilityAccountNumber")
                    }
                }
            }

            if showsStoredValueSection {
                Section("储值账户") {
                    if billType == .expense {
                        Toggle("这是储值充值", isOn: $isStoredValueRecharge)
                    }

                    if requiresStoredValueAccount {
                        storedValueAccountPicker

                        if let selectedAccount {
                            LabeledContent("当前余额", value: AppFormatters.money(cents: selectedAccount.balanceCents))
                        }
                    }

                    Button("添加储值账户", systemImage: "plus") {
                        showsStoredValueAccountForm = true
                    }
                }
            }

            if showsGroupBuyFields {
                Section("团购") {
                    Toggle("设置有效期", isOn: $hasGroupBuyValidUntil)

                    if hasGroupBuyValidUntil {
                        DatePicker(
                            "有效期",
                            selection: $groupBuyValidUntil,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }
            }

            if showsTransportFields {
                Section("出行信息") {
                    VStack(spacing: 0) {
                        // 起点
                        LabeledContent("起点") {
                            TextField("请输入起点", text: $startLocation)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .focused($focusedField, equals: "startLocation")
                        }

                        // 起点 / 终点之间的交换按钮
                        ZStack {
                            Divider()

                            FormRowIconButton(
                                systemImage: "arrow.up.arrow.down",
                                tint: AppPalette.accent,
                                accessibilityLabel: AppLocalization.string("交换起点和终点"),
                                action: swapLocations
                            )
                            .background {
                                Color(uiColor: .systemBackground)
                                    .padding(.horizontal, 4)
                            }
                        }
                        .frame(height: 32)

                        // 终点
                        LabeledContent("终点") {
                            TextField("请输入终点", text: $endLocation)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .focused($focusedField, equals: "endLocation")
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("线路")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        TextField("请输入线路", text: $transportLines, axis: .vertical)
                            .lineLimit(1...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: "transportLines")
                    }
                }
            }

            EditablePhotoInputSection(
                imageData: $imageData,
                imageAssetID: $imageAssetID,
                coordinator: photoInputCoordinator
            )

            Section("备注") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("备注")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    TextField("请输入备注", text: $note, axis: .vertical)
                        .lineLimit(3...)
                        .focused($focusedField, equals: "note")
                }
            }
        }
        .appFormStyle()
        .dismissesKeyboardOnTap(focusedField: $focusedField)
        .navigationTitle(bill == nil ? "添加账单" : "编辑账单")
        .appNavigationStyle()
        .editablePhotoInputPresentation(
            coordinator: photoInputCoordinator,
            imageData: $imageData,
            imageAssetID: $imageAssetID,
            mediaAssetRepository: container.mediaAssetRepository
        )
        .appSheet(isPresented: $showsStoredValueAccountForm) {
            StoredValueAccountFormView(viewModel: viewModel) { account in
                selectedStoredValueAccountID = account.id
                if billType == .expense {
                    isStoredValueRecharge = true
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: cancel)
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .disabled(isSaveDisabled)
            }
        }
        .onChange(of: originalAmountText) {
            handleOriginalAmountChange()
        }
        .onChange(of: discountAmountText) {
            handleDiscountAmountChange()
        }
        .onChange(of: discountRateText) {
            handleDiscountRateChange()
        }
        .onChange(of: finalAmountText) {
            handleFinalAmountChange()
        }
        .onChange(of: billType) { oldType, _ in
            let total = finalAmountCents.flatMap { amount in
                oldType == .expense && pricingMode == .totalDiscount ? amount : quantity.flatMap { BillPricing.total(unit: amount, quantity: $0) }
            }
            let unit = total.flatMap { total in quantity.flatMap { BillPricing.exactUnit(total: total, quantity: $0) } }
            pricingChanged = true
            pricingMode = .totalDiscount
            originalAmountText = unit.map { AppFormatters.amountInput(cents: $0) } ?? ""
            finalAmountText = (billType == .expense ? total : unit).map { AppFormatters.amountInput(cents: $0) } ?? ""
            discountAmountText = ""
            discountRateText = ""
            handleBillTypeChange()
        }
        .onChange(of: quantityText) {
            pricingChanged = true
            syncAmountsFromOriginalAmount()
        }
        .onChange(of: isStoredValueRecharge) {
            if isStoredValueRecharge == false, billType == .expense {
                selectedStoredValueAccountID = nil
            }
        }
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedNote: String? {
        let value = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var normalizedStartLocation: String? {
        guard showsTransportFields else { return nil }

        let value = startLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var normalizedEndLocation: String? {
        guard showsTransportFields else { return nil }

        let value = endLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var normalizedTransportLines: String? {
        guard showsTransportFields else { return nil }

        let lines = transportLines
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isEmpty == false }

        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private var normalizedUtilityAccountNumber: String? {
        guard showsUtilityFields else { return nil }

        let value = utilityAccountNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func swapLocations() {
        let start = startLocation
        startLocation = endLocation
        endLocation = start
    }

    private var showsTransportFields: Bool {
        (billType == .expense || billType == .storedValueUse) && category == .transport
    }

    private var showsGroupBuyFields: Bool {
        billType == .expense && category == .groupBuy
    }

    private var showsUtilityFields: Bool {
        (billType == .expense || billType == .storedValueUse) && category == .utility
    }

    private var showsStoredValueSection: Bool {
        billType == .expense || billType == .storedValueUse
    }

    private var requiresStoredValueAccount: Bool {
        billType == .storedValueUse || (billType == .expense && isStoredValueRecharge)
    }

    private var selectedAccount: StoredValueAccount? {
        viewModel.storedValueAccount(id: selectedStoredValueAccountID)
    }

    private var storedValueAccountIDForSave: String? {
        requiresStoredValueAccount ? selectedStoredValueAccountID : nil
    }

    private var amountInputTitle: String {
        if billType == .expense && pricingMode == .unitPrice { return "优惠后单价" }
        if isMultiple { return billType == .expense ? "实付合计" : "单价" }
        return switch billType {
        case .expense:
            "实付"
        case .income:
            "金额"
        case .storedValueUse:
            "扣减"
        }
    }

    private var amountInputPlaceholder: String {
        switch billType {
        case .expense:
            "请输入实付金额"
        case .income:
            "请输入金额"
        case .storedValueUse:
            "请输入扣减金额"
        }
    }

    private var groupBuyValidUntilMilliseconds: Int64? {
        guard showsGroupBuyFields, hasGroupBuyValidUntil else { return nil }
        return BillsViewModel.milliseconds(for: groupBuyValidUntil)
    }

    private var storedValueAccountPicker: some View {
        Picker("账户", selection: $selectedStoredValueAccountID) {
            Text("请选择账户").tag(nil as String?)

            ForEach(viewModel.storedValueAccounts) { account in
                HStack {
                    Label(account.name, systemImage: account.accountKind.systemImage)

                    Spacer()

                    Text(AppFormatters.money(cents: account.balanceCents))
                        .foregroundStyle(.secondary)
                }
                    .tag(Optional(account.id))
            }
        }
    }

    private var discountInputRow: some View {
        LabeledContent(pricingMode == .unitPrice ? "每件优惠" : "整单优惠") {
            HStack(spacing: 8) {
                TextField("优惠金额", text: $discountAmountText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: "discountAmount")
                    .frame(minWidth: 72)

                Divider()
                    .frame(height: 22)

                HStack(spacing: 2) {
                    TextField("折扣", text: $discountRateText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: "discountRate")
                        .frame(minWidth: 46, maxWidth: 64)

                    Text("折")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var originalUnitCents: Int64? { AppFormatters.cents(from: originalAmountText) }

    private var keepsOriginalPricing: Bool {
        guard let initialPricing, quantity == initialPricing.quantity, billType == initialPricing.billType else { return false }
        if billType != .expense { return finalAmountCents == Self.initialFinal(initialPricing) }
        return originalUnitCents == (initialPricing.originalUnitPriceCents ?? initialPricing.originalAmountCents / max(1, initialPricing.quantity))
    }

    private var originalTotalCents: Int64? {
        if keepsOriginalPricing, let initialPricing { return initialPricing.originalAmountCents }
        guard let originalUnitCents, let quantity else { return nil }
        return BillPricing.total(unit: originalUnitCents, quantity: quantity)
    }

    private var originalAmountCents: Int64? {
        pricingMode == .totalDiscount ? originalTotalCents : originalUnitCents
    }

    private var discountAmountCents: Int64? {
        if discountAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return 0
        }

        return AppFormatters.cents(from: discountAmountText)
    }

    private var finalAmountCents: Int64? {
        AppFormatters.cents(from: finalAmountText)
    }

    private var discountRateFraction: Decimal? {
        BillPricing.discountRateFraction(discountRateText)
    }

    private var quantity: Int64? { BillPricing.quantity(quantityText) }
    private var isMultiple: Bool { (quantity ?? 1) > 1 }

    private var normalizedAmountValues: (original: Int64, discount: Int64, final: Int64)? {
        // 仅改文字时保留旧快照精确合计，不用反除出的单价重写金额。
        if !pricingChanged, let initialPricing, quantity != nil {
            return (initialPricing.originalAmountCents, initialPricing.discountAmountCents, initialPricing.finalAmountCents)
        }
        guard let quantity, let values = normalizedUnitValues else { return nil }
        if billType == .expense && pricingMode == .totalDiscount { return values }
        guard let final = BillPricing.total(unit: values.final, quantity: quantity) else { return nil }
        if billType != .expense { return (final, 0, final) }
        guard let original = originalTotalCents, final <= original else { return nil }
        return (original, original - final, final)
    }

    private func changePricingMode(_ mode: BillPricingMode) {
        guard mode != pricingMode else { return }
        let total = normalizedAmountValues?.final
        pricingChanged = true
        pricingMode = mode
        let value = total.flatMap { total in
            mode == .totalDiscount ? total : quantity.flatMap { BillPricing.exactUnit(total: total, quantity: $0) }
        }
        finalAmountText = value.map { AppFormatters.amountInput(cents: $0) } ?? ""
        amountCompanionField = "finalAmount"
        syncAmountsFromFinalAmount()
    }

    private var normalizedUnitValues: (original: Int64, discount: Int64, final: Int64)? {
        switch billType {
        case .expense:
            return normalizedExpenseAmountValues
        case .income, .storedValueUse:
            guard let finalAmountCents, finalAmountCents > 0 else {
                return nil
            }

            return (finalAmountCents, 0, finalAmountCents)
        }
    }

    private var normalizedExpenseAmountValues: (original: Int64, discount: Int64, final: Int64)? {
        guard let originalAmountCents, originalAmountCents > 0 else {
            return nil
        }

        switch amountCompanionField {
        case "discountAmount": return expenseAmountValuesFromDiscountAmount(originalCents: originalAmountCents)
        case "discountRate": return expenseAmountValuesFromDiscountRate(originalCents: originalAmountCents)
        default: return expenseAmountValuesFromFinalAmount(originalCents: originalAmountCents)
        }
    }

    private func expenseAmountValuesFromFinalAmount(originalCents: Int64) -> (original: Int64, discount: Int64, final: Int64)? {
        guard let finalAmountCents,
              (0...originalCents).contains(finalAmountCents) else {
            return nil
        }

        return (originalCents, originalCents - finalAmountCents, finalAmountCents)
    }

    private func expenseAmountValuesFromDiscountAmount(originalCents: Int64) -> (original: Int64, discount: Int64, final: Int64)? {
        guard let discountAmountCents,
              (0...originalCents).contains(discountAmountCents) else {
            return nil
        }

        return (originalCents, discountAmountCents, originalCents - discountAmountCents)
    }

    private func expenseAmountValuesFromDiscountRate(originalCents: Int64) -> (original: Int64, discount: Int64, final: Int64)? {
        guard let discountRateFraction,
              discountRateFraction >= 0,
              discountRateFraction <= 1,
              let finalCents = Self.finalCents(originalCents: originalCents, rateFraction: discountRateFraction) else {
            return nil
        }

        return (originalCents, originalCents - finalCents, finalCents)
    }

    private var isSaveDisabled: Bool {
        if trimmedTitle.isEmpty || normalizedAmountValues == nil {
            return true
        }

        // 团购有效期必填。
        if showsGroupBuyFields, hasGroupBuyValidUntil == false {
            return true
        }

        if requiresStoredValueAccount, selectedStoredValueAccountID == nil {
            return true
        }

        return false
    }

    private func cancel() {
        dismiss()
    }

    private func handleOriginalAmountChange() {
        guard focusedField == "originalAmount" else { return }
        pricingChanged = true
        guard beginAmountFieldUpdateIfNeeded() else { return }
        defer { isUpdatingAmountFields = false }
        syncAmountsFromOriginalAmount()
    }

    private func handleDiscountAmountChange() {
        guard focusedField == "discountAmount" else { return }
        pricingChanged = true
        guard beginAmountFieldUpdateIfNeeded() else { return }
        defer { isUpdatingAmountFields = false }
        amountCompanionField = "discountAmount"
        syncAmountsFromDiscountAmount()
    }

    private func handleDiscountRateChange() {
        guard focusedField == "discountRate" else { return }
        pricingChanged = true
        guard beginAmountFieldUpdateIfNeeded() else { return }
        defer { isUpdatingAmountFields = false }
        amountCompanionField = "discountRate"
        syncAmountsFromDiscountRate()
    }

    private func handleFinalAmountChange() {
        guard focusedField == "finalAmount" else { return }
        pricingChanged = true
        guard beginAmountFieldUpdateIfNeeded() else { return }
        defer { isUpdatingAmountFields = false }
        amountCompanionField = "finalAmount"
        syncAmountsFromFinalAmount()
    }

    private func handleBillTypeChange() {
        switch billType {
        case .expense:
            if originalAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                originalAmountText = finalAmountText
            }
            guard beginAmountFieldUpdateIfNeeded() else { return }
            defer { isUpdatingAmountFields = false }
            amountCompanionField = "finalAmount"
            syncAmountsFromFinalAmount()
        case .income:
            if finalAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalAmountText = originalAmountText
            }
            discountAmountText = ""
            discountRateText = ""
            isStoredValueRecharge = false
            selectedStoredValueAccountID = nil
        case .storedValueUse:
            if finalAmountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalAmountText = originalAmountText
            }
            discountAmountText = ""
            discountRateText = ""
            isStoredValueRecharge = false
            if selectedStoredValueAccountID == nil {
                selectedStoredValueAccountID = viewModel.storedValueAccounts.first?.id
            }
        }
    }

    private func beginAmountFieldUpdateIfNeeded() -> Bool {
        if isUpdatingAmountFields {
            return false
        }

        isUpdatingAmountFields = true
        return true
    }

    private func syncAmountsFromOriginalAmount() {
        guard billType == .expense else { return }
        if pricingMode == .totalDiscount {
            amountCompanionField = "discountAmount"
            syncAmountsFromDiscountAmount()
        } else {
            amountCompanionField = "finalAmount"
            syncAmountsFromFinalAmount()
        }
    }

    private func syncAmountsFromFinalAmount() {
        guard billType == .expense,
              let originalAmountCents,
              originalAmountCents > 0,
              let finalAmountCents
        else {
            updateDiscountFields(discountCents: nil, originalCents: originalAmountCents)
            return
        }

        guard finalAmountCents <= originalAmountCents else {
            updateDiscountFields(discountCents: nil, originalCents: originalAmountCents)
            return
        }

        updateDiscountFields(
            discountCents: originalAmountCents - finalAmountCents,
            originalCents: originalAmountCents
        )
    }

    private func syncAmountsFromDiscountAmount() {
        guard billType == .expense,
              let originalAmountCents,
              originalAmountCents > 0,
              let discountAmountCents
        else {
            updateFinalAndRateFields(finalCents: nil, originalCents: originalAmountCents)
            return
        }

        guard discountAmountCents <= originalAmountCents else {
            updateFinalAndRateFields(finalCents: nil, originalCents: originalAmountCents)
            return
        }

        updateFinalAndRateFields(
            finalCents: originalAmountCents - discountAmountCents,
            originalCents: originalAmountCents
        )
    }

    private func syncAmountsFromDiscountRate() {
        guard billType == .expense,
              let originalAmountCents,
              originalAmountCents > 0,
              let rateFraction = discountRateFraction
        else {
            updateFinalAndDiscountFields(finalCents: nil, originalCents: originalAmountCents)
            return
        }

        let normalizedRateFraction = min(max(rateFraction, Decimal(0)), Decimal(1))
        guard let finalCents = Self.finalCents(originalCents: originalAmountCents, rateFraction: normalizedRateFraction) else {
            updateFinalAndDiscountFields(finalCents: nil, originalCents: originalAmountCents)
            return
        }

        updateFinalAndDiscountFields(finalCents: finalCents, originalCents: originalAmountCents)
    }

    private func updateDiscountFields(discountCents: Int64?, originalCents: Int64?) {
        if let discountCents, focusedField != "discountAmount" {
            discountAmountText = AppFormatters.amountInput(cents: discountCents)
        } else if focusedField != "discountAmount" {
            discountAmountText = ""
        }

        updateDiscountRateText(
            finalCents: originalCents.flatMap { original in
                discountCents.map { max(0, original - $0) }
            },
            originalCents: originalCents
        )
    }

    private func updateFinalAndRateFields(finalCents: Int64?, originalCents: Int64?) {
        if let finalCents, focusedField != "finalAmount" {
            finalAmountText = AppFormatters.amountInput(cents: finalCents)
        } else if focusedField != "finalAmount" {
            finalAmountText = ""
        }

        updateDiscountRateText(finalCents: finalCents, originalCents: originalCents)
    }

    private func updateFinalAndDiscountFields(finalCents: Int64?, originalCents: Int64?) {
        if let finalCents, focusedField != "finalAmount" {
            finalAmountText = AppFormatters.amountInput(cents: finalCents)
        } else if focusedField != "finalAmount" {
            finalAmountText = ""
        }

        if let originalCents, let finalCents, focusedField != "discountAmount" {
            discountAmountText = AppFormatters.amountInput(cents: max(0, originalCents - finalCents))
        } else if focusedField != "discountAmount" {
            discountAmountText = ""
        }
    }

    private func updateDiscountRateText(finalCents: Int64?, originalCents: Int64?) {
        guard focusedField != "discountRate" else { return }

        guard let originalCents,
              originalCents > 0,
              let finalCents
        else {
            discountRateText = ""
            return
        }

        discountRateText = Self.discountRateInput(originalCents: originalCents, finalCents: finalCents)
    }

    private func save() {
        guard let amountValues = normalizedAmountValues else {
            return
        }

        var record = bill ?? viewModel.makeBill(
            title: trimmedTitle,
            originalAmountCents: amountValues.original,
            discountAmountCents: amountValues.discount,
            finalAmountCents: amountValues.final,
            billType: billType,
            categoryRawValue: categoryRawValue,
            paymentMethod: paymentMethod,
            note: normalizedNote,
            startLocation: normalizedStartLocation,
            endLocation: normalizedEndLocation,
            transportLines: normalizedTransportLines,
            occurredDate: occurredDate,
            imageData: imageReference.independentData,
            imageAssetID: imageReference.assetID,
            storedValueAccountID: storedValueAccountIDForSave,
            utilityAccountNumber: normalizedUtilityAccountNumber
        )

        record.title = trimmedTitle
        record.quantity = quantity ?? 1
        record.pricingMode = pricingMode.rawValue
        record.originalUnitPriceCents = keepsOriginalPricing ? initialPricing?.originalUnitPriceCents : (billType == .expense ? originalUnitCents : finalAmountCents)
        record.unitPriceCents = !pricingChanged && initialPricing != nil ? initialPricing?.unitPriceCents : (billType != .expense || pricingMode == .unitPrice ? finalAmountCents : nil)
        record.originalAmountCents = amountValues.original
        record.discountAmountCents = amountValues.discount
        record.finalAmountCents = amountValues.final
        record.transactionType = billType.rawValue
        record.category = categoryRawValue
        record.paymentMethod = paymentMethod.rawValue
        record.note = normalizedNote
        record.startLocation = normalizedStartLocation
        record.endLocation = normalizedEndLocation
        record.transportLines = normalizedTransportLines
        record.utilityAccountNumber = normalizedUtilityAccountNumber
        record.occurredAt = BillsViewModel.milliseconds(for: occurredDate)
        record.setImageReference(imageReference)
        record.groupBuyValidUntil = groupBuyValidUntilMilliseconds
        record.storedValueAccountID = storedValueAccountIDForSave

        Task {
            await viewModel.save(record)
            dismiss()
        }
    }

    private var categoryRawValue: String {
        switch billType {
        case .expense, .storedValueUse:
            category.rawValue
        case .income:
            incomeCategory.rawValue
        }
    }

    private var imageReference: ImageReference {
        ImageReference(data: imageData, assetID: imageAssetID)
    }

    private static func initialFinal(_ bill: BillRecord) -> Int64 {
        if bill.billType == .expense && bill.pricingMode != BillPricingMode.unitPrice.rawValue { return bill.finalAmountCents }
        return bill.unitPriceCents ?? bill.finalAmountCents / max(1, bill.quantity)
    }

    private static func initialOriginal(_ bill: BillRecord) -> Int64 {
        if bill.pricingMode != BillPricingMode.unitPrice.rawValue { return bill.originalAmountCents }
        return bill.originalUnitPriceCents ?? bill.originalAmountCents / max(1, bill.quantity)
    }

    private static func discountRateInput(for bill: BillRecord?) -> String {
        guard let bill, bill.billType == .expense else { return "" }
        return discountRateInput(originalCents: initialOriginal(bill), finalCents: initialFinal(bill))
    }

    private static func discountAmountInput(for bill: BillRecord?) -> String {
        guard let bill else { return "" }
        return AppFormatters.amountInput(cents: initialOriginal(bill) - initialFinal(bill))
    }

    private static func discountRateInput(originalCents: Int64, finalCents: Int64) -> String {
        guard originalCents > 0 else { return "" }

        let rate = truncatedDecimal(Decimal(finalCents) / Decimal(originalCents) * Decimal(10), scale: 2)
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSDecimalNumber(decimal: rate)) ?? "\(rate)"
    }

    private static func finalCents(originalCents: Int64, rateFraction: Decimal) -> Int64? {
        let cents = truncatedDecimal(Decimal(originalCents) * rateFraction, scale: 0)
        return NSDecimalNumber(decimal: cents).int64Value
    }

    private static func truncatedDecimal(_ value: Decimal, scale: Int) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, scale, .down)
        return result
    }
}

private struct BillPricingHint: UIViewRepresentable {
    let message: String

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakStrategy = []
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let language = AppLocalization.currentLanguage.resourceIdentifier ?? Bundle.main.preferredLocalizations.first
        // 中文逐字换行，避免词组整体移到下一行后留下大段空白；英文保留单词边界。
        label.lineBreakMode = language?.hasPrefix("zh") == true ? .byCharWrapping : .byWordWrapping
        label.text = message
        label.font = .preferredFont(forTextStyle: .footnote, compatibleWith: label.traitCollection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

struct StoredValueAccountFormView: View {
    @Environment(\.dismiss) private var dismiss
    let account: StoredValueAccount?
    let viewModel: BillsViewModel
    let onSave: (StoredValueAccount) -> Void

    @State private var name = ""
    @State private var kind: StoredValueAccountKind = .transitCard
    @State private var balanceText = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case name
        case balance
    }

    init(
        account: StoredValueAccount? = nil,
        viewModel: BillsViewModel,
        onSave: @escaping (StoredValueAccount) -> Void
    ) {
        self.account = account
        self.viewModel = viewModel
        self.onSave = onSave
        _name = State(initialValue: account?.name ?? "")
        _kind = State(initialValue: account?.accountKind ?? .transitCard)
        _balanceText = State(initialValue: account.map { AppFormatters.amountInput(cents: $0.balanceCents) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("账户") {
                    LabeledContent("名称") {
                        TextField(defaultName, text: $name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                    }

                    Picker("类型", selection: $kind) {
                        ForEach(StoredValueAccountKind.allCases) { kind in
                            Label(kind.titleKey, systemImage: kind.systemImage)
                                .tag(kind)
                        }
                    }
                }

                Section("余额") {
                    LabeledContent("当前余额") {
                        TextField("请输入余额", text: $balanceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .balance)
                    }
                }
            }
            .appFormStyle()
            .dismissesKeyboardOnTap(focusedField: $focusedField)
            .navigationTitle(account == nil ? "添加储值账户" : "编辑储值账户")
            .appNavigationStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: dismiss.callAsFunction)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(isSaveDisabled)
                }
            }
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var defaultName: String {
        kind.localizedTitle
    }

    private var normalizedName: String {
        trimmedName.isEmpty ? defaultName : trimmedName
    }

    private var balanceCents: Int64? {
        if balanceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return 0
        }

        return AppFormatters.cents(from: balanceText)
    }

    private var isSaveDisabled: Bool {
        balanceCents == nil
    }

    private func save() {
        guard let balanceCents else { return }

        var record = account ?? viewModel.makeStoredValueAccount(
            name: normalizedName,
            kind: kind,
            balanceCents: balanceCents
        )
        record.name = normalizedName
        record.kind = kind.rawValue
        record.balanceCents = balanceCents

        Task {
            if let savedAccount = await viewModel.saveStoredValueAccount(record) {
                onSave(savedAccount)
                dismiss()
            }
        }
    }
}
