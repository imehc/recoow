import SwiftUI

struct BillFormView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var pricing: BillPricingDraft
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
    @State private var showsStoredValueAccountForm = false
    @State private var photoInputCoordinator = EditablePhotoInputCoordinator()
    @FocusState private var focusedField: String?

    let bill: BillRecord?
    let viewModel: BillsViewModel

    init(bill: BillRecord?, viewModel: BillsViewModel, prefillBill: BillRecord? = nil) {
        self.bill = bill
        self.viewModel = viewModel

        let initialBill = bill ?? prefillBill
        _title = State(initialValue: initialBill?.title ?? "")
        _pricing = State(initialValue: BillPricingDraft(bill: initialBill, isDuplicate: bill == nil && prefillBill != nil))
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
    }

    private var billType: BillType { pricing.billType }

    var body: some View {
        Form {
            Section("基础信息") {
                Picker("类型", selection: Binding(get: { pricing.billType }, set: changeBillType)) {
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
                LabeledContent("数量") {
                    TextField("数量", text: pricingBinding(\.quantityText, edit: { $0.editingQuantity($1) }))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: "quantity")
                        .accessibilityIdentifier("bill_quantity")
                }
                if pricing.error == .quantityNotDivisible {
                    FormFeedbackView(message: AppLocalization.string("无法按当前单价整除，请调整单价或手动填写数量"),
                                     systemImage: "exclamationmark.circle", color: AppPalette.red)
                } else if pricing.quantity == nil && !pricing.quantityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    FormFeedbackView(message: AppLocalization.string("请输入大于 0 的整数数量"), systemImage: "exclamationmark.circle", color: AppPalette.red)
                } else if pricing.quantityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    BillPricingHint(message: AppLocalization.string("输入数量，或填单价由总价反算"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if billType == .expense {
                    if pricing.showUnitFields {
                        LabeledContent("原单价") {
                            TextField(originalUnitPlaceholder, text: pricingBinding(\.originalUnitText, edit: { $0.editingOriginalUnit($1) }))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: "originalUnit")
                                .accessibilityIdentifier("bill_original_unit")
                        }
                    }
                    LabeledContent(originalTotalLabel) {
                        TextField(originalTotalPlaceholder, text: pricingBinding(\.originalTotalText, edit: { $0.editingOriginalTotal($1) }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: "originalAmount")
                    }
                    discountInputRow
                    if pricing.isRateInvalid {
                        FormFeedbackView(message: AppLocalization.string("请输入 0～10 之间的折扣。"),
                                         systemImage: "exclamationmark.circle", color: AppPalette.red)
                    }
                    if pricing.showUnitFields {
                        LabeledContent("折后单价") {
                            TextField(unitPricePlaceholder, text: pricingBinding(\.unitPriceText, edit: { $0.editingUnitPrice($1) }))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: "unitPrice")
                                .accessibilityIdentifier("bill_unit_price")
                        }
                    }
                    LabeledContent(pricing.showUnitFields ? "实付合计" : "实付") {
                        TextField(finalTotalPlaceholder, text: pricingBinding(\.finalTotalText, edit: { $0.editingFinalTotal($1) }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: "finalTotal")
                            .accessibilityIdentifier("bill_final_total")
                    }
                } else {
                    if pricing.showUnitFields {
                        LabeledContent("单价") {
                            TextField(unitPricePlaceholder, text: pricingBinding(\.unitPriceText, edit: { $0.editingUnitPrice($1) }))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: "unitPrice")
                                .accessibilityIdentifier("bill_unit_price")
                        }
                    }
                    LabeledContent(amountInputTitle) {
                        TextField(amountInputPlaceholder, text: pricingBinding(\.finalTotalText, edit: { $0.editingFinalTotal($1) }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: "finalAmount")
                    }
                }
                if pricing.error == .amountOutOfRange {
                    FormFeedbackView(message: AppLocalization.string("请检查金额，实付合计和优惠不能超过原价合计。"),
                                     systemImage: "exclamationmark.circle", color: AppPalette.red)
                } else if pricing.error == .amountOverflow {
                    FormFeedbackView(message: AppLocalization.string("金额与数量乘积超出支持范围。"),
                                     systemImage: "exclamationmark.circle", color: AppPalette.red)
                } else if pricing.normalizedAmounts == nil, pricing.quantity != nil, !pricing.isRateInvalid, pricing.hasAnyAmountInput {
                    FormFeedbackView(message: AppLocalization.string("请检查金额，实付合计和优惠不能超过原价合计。"),
                                     systemImage: "exclamationmark.circle", color: AppPalette.red)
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

                    if billType == .expense && isStoredValueRecharge {
                        BillPricingHint(message: AppLocalization.string("充值按原价（面值）计入储值余额。"))
                            .frame(maxWidth: .infinity, alignment: .leading)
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

    private var originalTotalLabel: String {
        let key: String
        if isStoredValueRecharge {
            key = pricing.showUnitFields ? "原价合计（面值）" : "原价（面值）"
        } else {
            key = pricing.showUnitFields ? "原价合计" : "原价"
        }
        return AppLocalization.string(key)
    }

    private var originalTotalPlaceholder: String {
        if let cents = pricing.implicitOriginalPlaceholderCents {
            return AppLocalization.format("默认同实付 %@", AppFormatters.money(cents: cents))
        }
        return AppLocalization.string(pricing.showUnitFields ? "请输入原价合计" : "请输入原价")
    }

    private var originalUnitPlaceholder: String {
        if let approx = pricing.approxOriginalUnitCents {
            return AppLocalization.format("约 %@/件", AppFormatters.money(cents: approx))
        }
        return AppLocalization.string("请输入原单价")
    }

    private var finalTotalPlaceholder: String {
        if let cents = pricing.implicitFinalPlaceholderCents {
            return AppLocalization.format("默认同原价 %@", AppFormatters.money(cents: cents))
        }
        return AppLocalization.string(pricing.showUnitFields ? "请输入实付合计" : "请输入实付金额")
    }

    private var unitPricePlaceholder: String {
        if let approx = pricing.approxUnitPriceCents {
            return AppLocalization.format("约 %@/件", AppFormatters.money(cents: approx))
        }
        return AppLocalization.string(billType == .expense ? "请输入折后单价" : "请输入单价")
    }

    private var amountInputTitle: String {
        let key: String = switch billType {
        case .income:
            pricing.showUnitFields ? "金额合计" : "金额"
        case .storedValueUse:
            pricing.showUnitFields ? "扣减合计" : "扣减"
        case .expense:
            pricing.showUnitFields ? "实付合计" : "实付"
        }
        return AppLocalization.string(key)
    }

    private var amountInputPlaceholder: String {
        let key: String = switch billType {
        case .income:
            "请输入金额"
        case .storedValueUse:
            "请输入扣减金额"
        case .expense:
            "请输入实付金额"
        }
        return AppLocalization.string(key)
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

    private func pricingBinding(_ keyPath: KeyPath<BillPricingDraft, String>,
                                edit: @escaping (BillPricingDraft, String) -> BillPricingDraft) -> Binding<String> {
        Binding(
            get: { pricing[keyPath: keyPath] },
            set: { newValue in
                guard newValue != pricing[keyPath: keyPath] else { return }
                pricing = edit(pricing, newValue)
            }
        )
    }

    private func changeBillType(_ newType: BillType) {
        guard newType != pricing.billType else { return }
        pricing = pricing.changingBillType(newType)
        switch newType {
        case .expense:
            break
        case .income:
            isStoredValueRecharge = false
            selectedStoredValueAccountID = nil
        case .storedValueUse:
            isStoredValueRecharge = false
            if selectedStoredValueAccountID == nil {
                selectedStoredValueAccountID = viewModel.storedValueAccounts.first?.id
            }
        }
    }

    private var discountInputRow: some View {
        LabeledContent("优惠") {
            HStack(spacing: 8) {
                TextField("优惠金额", text: pricingBinding(\.discountText, edit: { $0.editingDiscount($1) }))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: "discountAmount")
                    .frame(minWidth: 72)

                Divider()
                    .frame(height: 22)

                HStack(spacing: 2) {
                    TextField("折扣", text: pricingBinding(\.rateText, edit: { $0.editingRate($1) }))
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

    private var isSaveDisabled: Bool {
        if trimmedTitle.isEmpty || pricing.normalizedAmounts == nil {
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

    private func save() {
        guard let amountValues = pricing.normalizedAmounts else {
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
        record.quantity = pricing.quantity ?? 1
        record.pricingMode = pricing.savedPricingMode.rawValue
        record.originalUnitPriceCents = pricing.savedOriginalUnitPriceCents
        record.unitPriceCents = pricing.savedUnitPriceCents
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
