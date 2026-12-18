import SwiftUI

/// One "check before you pay" attempt: what the user entered plus the engine's verdict.
struct CheckSession: Identifiable {
    let id = UUID()
    let merchant: String
    let amountPaisa: Int
    let envelope: EnvelopeName
    let remainingDays: Int
    let response: SimulatePurchaseResponse
}

struct PayCheckView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var merchant = "Snitch sneakers"
    @State private var amountText = "2400"
    @State private var envelope: EnvelopeName = .lifestyle
    @State private var session: CheckSession?
    @State private var isChecking = false
    @State private var categorizing: Set<String> = []
    @FocusState private var focusedField: Field?

    private enum Field { case merchant, amount }

    private struct Preset: Identifiable {
        let id: String
        let merchant: String
        let rupees: Int
        let envelope: EnvelopeName
        let icon: String
    }

    private let presets: [Preset] = [
        Preset(id: "Midnight snack", merchant: "Zomato", rupees: 349, envelope: .food, icon: "moon.stars.fill"),
        Preset(id: "Metro recharge", merchant: "DMRC Metro card", rupees: 200, envelope: .commute, icon: "tram.fill"),
        Preset(id: "New sneakers", merchant: "Snitch sneakers", rupees: 2400, envelope: .lifestyle, icon: "shoeprints.fill"),
        Preset(id: "Concert tickets", merchant: "Concert tickets", rupees: 4500, envelope: .lifestyle, icon: "music.mic"),
    ]

    private var amountPaisa: Int {
        (Int(amountText) ?? 0) * 100
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    errorBanner
                    payCard
                    presetsSection
                    recentPaymentsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(PPScreenBackground())
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                PPScreenHeader(title: "Pay & Check", subtitle: "See what a payment does to your month before you pay")
            }
            .safeAreaInset(edge: .bottom) {
                checkButton
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .sheet(item: $session) { session in
                RealityCheckSheet(session: session)
            }
            .onChange(of: amountText) { _, newValue in
                let digits = String(newValue.filter(\.isNumber).prefix(7))
                if digits != newValue { amountText = digits }
            }
        }
    }

    // MARK: - Error banner

    @ViewBuilder
    private var errorBanner: some View {
        if let error = viewModel.errorMessage {
            PPErrorBanner(message: error) { viewModel.errorMessage = nil }
        }
    }

    // MARK: - Pay card

    private var payCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: "storefront.fill", tint: PP.accent, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Paying to")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                    TextField("Shop name or UPI ID", text: $merchant)
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                        .focused($focusedField, equals: .merchant)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .amount }
                }
            }

            Rectangle()
                .fill(PP.hairline)
                .frame(height: 1)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Spacer()
                Text("₹")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(PP.textSecondary)
                TextField("0", text: $amountText)
                    .keyboardType(.numberPad)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .foregroundStyle(PP.ink)
                    .fixedSize()
                    .focused($focusedField, equals: .amount)
                    .accessibilityLabel("Amount in rupees")
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .amount }

            VStack(alignment: .leading, spacing: 8) {
                Text("Pay from")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PP.ink)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(EnvelopeName.allCases) { name in
                                envelopeChip(name)
                                    .id(name)
                            }
                        }
                    }
                    .scrollClipDisabled()
                    .onAppear { proxy.scrollTo(envelope, anchor: .center) }
                    .onChange(of: envelope) { _, newValue in
                        withAnimation(reduceMotion ? nil : .snappy) {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }

            previewRow
        }
        .ppCard(padding: 18)
    }

    private func envelopeChip(_ name: EnvelopeName) -> some View {
        let isSelected = envelope == name
        let balance = viewModel.wallet?.envelope(name).balancePaisa ?? 0
        return Button {
            withAnimation(reduceMotion ? nil : .snappy) { envelope = name }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label(name.displayName, systemImage: name.symbolName)
                    .font(.subheadline.weight(.semibold))
                Text(CurrencyFormatter.formatINR(paisa: balance))
                    .font(.caption)
                    .opacity(0.85)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(isSelected ? Color.white : name.tint)
            .background(
                isSelected ? name.tint : name.tint.opacity(0.1),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name.displayName), \(CurrencyFormatter.formatINR(paisa: balance)) available")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Quick, local preview. The authoritative answer comes from the engine on "Check".
    @ViewBuilder
    private var previewRow: some View {
        if let wallet = viewModel.wallet, amountPaisa > 0 {
            let balance = wallet.envelope(envelope).balancePaisa
            let backups = [EnvelopeName.buffer, .lifestyle]
                .filter { $0 != envelope }
                .reduce(0) { $0 + wallet.envelope($1).balancePaisa }

            if envelope == .goalPocket {
                previewLine(
                    icon: "hand.raised.fill",
                    tint: PP.warning,
                    text: "This comes out of your Goal Pocket."
                )
            } else if amountPaisa <= balance {
                previewLine(
                    icon: "checkmark.circle.fill",
                    tint: PP.success,
                    text: "Fits in \(envelope.displayName). \(CurrencyFormatter.formatINR(paisa: balance - amountPaisa)) left after this."
                )
            } else if amountPaisa <= balance + backups {
                previewLine(
                    icon: "arrow.triangle.branch",
                    tint: PP.warning,
                    text: "\(CurrencyFormatter.formatINR(paisa: amountPaisa - balance)) more than \(envelope.displayName) has. Your backup envelopes would cover it."
                )
            } else {
                previewLine(
                    icon: "exclamationmark.triangle.fill",
                    tint: PP.danger,
                    text: "Too big for your spending envelopes. This would need your Goal Pocket."
                )
            }
        }
    }

    private func previewLine(icon: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(PP.ink)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            PPSectionHeader(title: "Try a quick demo")
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                ForEach(presets) { preset in
                    Button {
                        focusedField = nil
                        withAnimation(reduceMotion ? nil : .snappy) {
                            merchant = preset.merchant
                            amountText = String(preset.rupees)
                            envelope = preset.envelope
                        }
                    } label: {
                        HStack(spacing: 10) {
                            PPIconBadge(systemName: preset.icon, tint: preset.envelope.tint, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.id)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(PP.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text("₹\(preset.rupees) · \(preset.envelope.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .ppCard(padding: 12)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Recent payments

    private var recentPaymentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            PPSectionHeader(title: "Recent payments", trailing: "AI sorts them into envelopes")

            if viewModel.transactions.isEmpty {
                Text("No payments loaded yet.")
                    .font(.footnote)
                    .foregroundStyle(PP.textSecondary)
                    .ppCard()
            } else {
                VStack(spacing: 0) {
                    let txns = Array(viewModel.transactions.prefix(10))
                    ForEach(Array(txns.enumerated()), id: \.element.id) { index, txn in
                        transactionRow(txn)
                        if index < txns.count - 1 {
                            Rectangle()
                                .fill(PP.hairline)
                                .frame(height: 1)
                                .padding(.leading, 66)
                        }
                    }
                }
                .ppCard(padding: 0)
            }
        }
    }

    private func transactionRow(_ txn: Transaction) -> some View {
        let isCredit = txn.type == "CREDIT"
        return HStack(alignment: .top, spacing: 12) {
            Text(String(txn.merchantName.prefix(1)).uppercased())
                .font(.headline)
                .foregroundStyle(PP.accent)
                .frame(width: 40, height: 40)
                .background(PP.blueSoft, in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(txn.merchantName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PP.ink)
                    .lineLimit(1)
                Text(transactionCaption(txn))
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)

                if let cat = viewModel.categorizations[txn.txnId] {
                    HStack(spacing: 6) {
                        PPChip(text: cat.envelope.displayName, systemImage: cat.envelope.symbolName, tint: cat.envelope.tint)
                        Text("\(Int(cat.confidence * 100))% sure")
                            .font(.caption2)
                            .foregroundStyle(PP.textSecondary)
                    }
                    Text(cat.reason)
                        .font(.caption2)
                        .foregroundStyle(PP.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                Text((isCredit ? "+" : "−") + CurrencyFormatter.formatINR(paisa: txn.amountPaisa))
                    .font(.subheadline.bold())
                    .foregroundStyle(isCredit ? PP.success : PP.ink)

                if viewModel.categorizations[txn.txnId] == nil && !isCredit {
                    if categorizing.contains(txn.txnId) {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            Task {
                                categorizing.insert(txn.txnId)
                                await viewModel.categorize(txnId: txn.txnId)
                                categorizing.remove(txn.txnId)
                            }
                        } label: {
                            Label("Sort", systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PP.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Sort \(txn.merchantName) with AI")
                    }
                }
            }
        }
        .padding(14)
    }

    private func transactionCaption(_ txn: Transaction) -> String {
        let when = PPDate.parse(txn.timestamp)
            .map { $0.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }
            ?? String(txn.timestamp.prefix(16))
        return "\(when) · \(txn.mode)"
    }

    // MARK: - Check button

    private var checkButton: some View {
        Button {
            Task { await runCheck() }
        } label: {
            HStack(spacing: 8) {
                if isChecking {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "checkmark.shield.fill")
                }
                Text(amountPaisa > 0 ? "Check & pay \(CurrencyFormatter.formatINR(paisa: amountPaisa))" : "Enter an amount")
            }
        }
        .buttonStyle(PPPrimaryButtonStyle())
        .disabled(isChecking || amountPaisa <= 0 || merchant.trimmingCharacters(in: .whitespaces).isEmpty)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func runCheck() async {
        focusedField = nil
        guard amountPaisa > 0 else { return }
        isChecking = true
        defer { isChecking = false }

        let days = viewModel.safeToSpend?.daysRemaining ?? 13
        let name = merchant.trimmingCharacters(in: .whitespaces)
        if let res = await viewModel.simulatePurchase(
            purchaseDesc: name,
            amountPaisa: amountPaisa,
            envelope: envelope,
            remainingDays: days,
            commit: false
        ) {
            session = CheckSession(
                merchant: name,
                amountPaisa: amountPaisa,
                envelope: envelope,
                remainingDays: days,
                response: res
            )
        }
    }
}

// MARK: - Reality Check sheet

struct RealityCheckSheet: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    let session: CheckSession

    @State private var outcome: Outcome?
    @State private var isPaying = false

    private enum Outcome {
        case paid(SimulatePurchaseResponse)
        case skipped
    }

    private enum Verdict {
        case clear, spillover, goal, blocked

        init(_ status: SpendStatus) {
            switch status {
            case .completed: self = .clear
            case .completedWithSpillover: self = .spillover
            case .requiresRealityCheck: self = .goal
            case .rejected: self = .blocked
            }
        }

        var tint: Color {
            switch self {
            case .clear: return PP.success
            case .spillover, .goal: return PP.warning
            case .blocked: return PP.danger
            }
        }

        var icon: String {
            switch self {
            case .clear: return "checkmark.circle.fill"
            case .spillover: return "arrow.triangle.branch"
            case .goal: return "hand.raised.fill"
            case .blocked: return "xmark.octagon.fill"
            }
        }

        var title: String {
            switch self {
            case .clear: return "You're good to go"
            case .spillover: return "This borrows from your backups"
            case .goal: return "Hold on, this touches your goal"
            case .blocked: return "Not enough in your wallet"
            }
        }
    }

    private var result: SpendResult { session.response.spendResult }
    private var verdict: Verdict { Verdict(result.status) }
    private var amount: String { CurrencyFormatter.formatINR(paisa: session.amountPaisa) }

    var body: some View {
        NavigationStack {
            Group {
                switch outcome {
                case .paid(let res):
                    paidView(res)
                case .skipped:
                    skippedView
                case nil:
                    reviewView
                }
            }
            .background(PP.background.ignoresSafeArea())
            .navigationTitle(outcome == nil ? "Reality Check" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if outcome == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isPaying)
    }

    // MARK: Review

    private var reviewView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: verdict.icon)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(verdict.tint)
                        .frame(width: 68, height: 68)
                        .background(verdict.tint.opacity(0.13), in: Circle())
                        .accessibilityHidden(true)
                    Text(verdict.title)
                        .font(.title3.bold())
                        .foregroundStyle(PP.ink)
                        .multilineTextAlignment(.center)
                    Text("\(amount) to \(session.merchant)")
                        .font(.subheadline)
                        .foregroundStyle(PP.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

                VStack(alignment: .leading, spacing: 8) {
                    Label("PocketPilot says", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PP.accent)
                    Text(session.response.realityCheck.message)
                        .font(.body)
                        .foregroundStyle(PP.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .ppCard()

                impactCard

                if !session.response.realityCheck.options.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        PPSectionHeader(title: "Smarter options")
                        ForEach(session.response.realityCheck.options) { option in
                            HStack(alignment: .top, spacing: 12) {
                                PPIconBadge(systemName: "lightbulb.fill", tint: PP.accent, size: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(option.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(PP.ink)
                                    Text(option.actionHint)
                                        .font(.caption)
                                        .foregroundStyle(PP.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .ppCard(padding: 14)
                        }
                    }
                }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            actionButtons
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(.bar)
        }
    }

    private var impactCard: some View {
        let wallet = session.response.wallet
        let safe = session.response.safeToSpend
        let before = wallet.envelope(session.envelope).balancePaisa
        let goalPart = (verdict == .goal && session.envelope != .goalPocket) ? result.shortfallPaisa : 0
        let spendableUsed = session.envelope == .goalPocket ? 0 : session.amountPaisa - goalPart
        let dailyAfter = max(0, safe.totalSpendablePaisa - spendableUsed) / max(1, safe.daysRemaining)
        // When the engine stops for a Reality Check it returns no breakdown yet; paying anyway
        // first empties the backup envelopes (Buffer, then Lifestyle), then uses the Goal Pocket.
        let breakdown: [String: Int]
        if verdict == .goal && session.envelope != .goalPocket {
            breakdown = Dictionary(uniqueKeysWithValues: [EnvelopeName.buffer, .lifestyle]
                .filter { $0 != session.envelope }
                .map { ($0.rawValue, wallet.envelope($0).balancePaisa) })
        } else {
            breakdown = result.debitedBreakdownPaisa
        }
        let borrowed = breakdown
            .filter { $0.key != session.envelope.rawValue && $0.key != EnvelopeName.goalPocket.rawValue && $0.value > 0 }
            .sorted { $0.key < $1.key }

        return VStack(alignment: .leading, spacing: 12) {
            PPSectionHeader(title: "What changes")

            impactRow(
                label: "\(session.envelope.displayName) envelope",
                before: CurrencyFormatter.formatINR(paisa: before),
                after: CurrencyFormatter.formatINR(paisa: max(0, before - session.amountPaisa))
            )

            ForEach(borrowed, id: \.key) { item in
                let name = EnvelopeName(rawValue: item.key)?.displayName ?? item.key
                impactRow(label: "Taken from \(name)", value: CurrencyFormatter.formatINR(paisa: item.value))
            }

            if goalPart > 0 {
                impactRow(
                    label: "Needed from Goal Pocket",
                    value: CurrencyFormatter.formatINR(paisa: goalPart),
                    tint: PP.warning
                )
            }

            if verdict != .blocked {
                impactRow(
                    label: "Safe to spend / day",
                    before: CurrencyFormatter.formatINR(paisa: safe.dailySafeToSpendPaisa),
                    after: CurrencyFormatter.formatINR(paisa: dailyAfter)
                )
            }
        }
        .ppCard()
    }

    private func impactRow(label: String, before: String, after: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
            Spacer()
            Text(before)
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
                .strikethrough(true, color: PP.textSecondary.opacity(0.6))
            Image(systemName: "arrow.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(PP.textSecondary)
            Text(after)
                .font(.subheadline.bold())
                .foregroundStyle(PP.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): from \(before) to \(after)")
    }

    private func impactRow(label: String, value: String, tint: Color = PP.ink) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch verdict {
        case .clear, .spillover:
            VStack(spacing: 10) {
                payButton(title: "Pay \(amount)", override: false)
                    .buttonStyle(PPPrimaryButtonStyle())
                Button("Not now") { outcome = .skipped }
                    .buttonStyle(PPSecondaryButtonStyle())
            }
        case .goal:
            VStack(spacing: 10) {
                Button {
                    outcome = .skipped
                } label: {
                    Label("Skip & save", systemImage: "leaf.fill")
                }
                .buttonStyle(PPPrimaryButtonStyle())

                payButton(title: "Pay anyway", override: true)
                    .buttonStyle(PPSecondaryButtonStyle())

                Text("Pay anyway uses your Goal Pocket. You can undo it from AI Log.")
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
                    .multilineTextAlignment(.center)
            }
        case .blocked:
            Button("Close") { dismiss() }
                .buttonStyle(PPPrimaryButtonStyle())
        }
    }

    private func payButton(title: String, override: Bool) -> some View {
        Button {
            Task { await pay(override: override) }
        } label: {
            HStack(spacing: 8) {
                if isPaying {
                    ProgressView()
                }
                Text(isPaying ? "Paying…" : title)
            }
        }
        .disabled(isPaying)
    }

    private func pay(override: Bool) async {
        isPaying = true
        defer { isPaying = false }
        let res = await viewModel.simulatePurchase(
            purchaseDesc: session.merchant,
            amountPaisa: session.amountPaisa,
            envelope: session.envelope,
            remainingDays: session.remainingDays,
            commit: true,
            allowRealityCheckOverride: override
        )
        if let res, res.spendResult.status == .completed || res.spendResult.status == .completedWithSpillover {
            withAnimation(.snappy) { outcome = .paid(res) }
        }
    }

    // MARK: Outcomes

    private func paidView(_ res: SimulatePurchaseResponse) -> some View {
        outcomeView(
            icon: "checkmark",
            tint: PP.success,
            title: "Paid \(amount)",
            subtitle: "to \(session.merchant)",
            detail: "Safe to spend is now \(CurrencyFormatter.formatINR(paisa: res.safeToSpend.dailySafeToSpendPaisa))/day. This payment is in your AI Log, and you can undo it there.",
            note: "Demo payment, recorded in your wallet ledger",
            showsLogButton: true
        )
    }

    private var skippedView: some View {
        outcomeView(
            icon: "leaf.fill",
            tint: PP.success,
            title: "Nice save!",
            subtitle: "\(amount) stays in your wallet",
            detail: verdict == .goal ? "Your Goal Pocket is untouched." : "Your envelopes are unchanged.",
            note: nil,
            showsLogButton: false
        )
    }

    private func outcomeView(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        detail: String,
        note: String?,
        showsLogButton: Bool
    ) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .background(tint, in: Circle())
                .symbolEffect(.bounce, value: title)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(PP.ink)
                Text(subtitle)
                    .font(.headline)
                    .foregroundStyle(PP.textSecondary)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(PP.ink)
                .multilineTextAlignment(.center)
                .ppCard()
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }
            Spacer()
            VStack(spacing: 10) {
                Button("Done") { dismiss() }
                    .buttonStyle(PPPrimaryButtonStyle())
                if showsLogButton {
                    Button("View in AI Log") {
                        viewModel.selectedTab = .log
                        dismiss()
                    }
                    .buttonStyle(PPSecondaryButtonStyle())
                }
            }
        }
        .padding(20)
    }
}

#Preview {
    PayCheckView()
        .environment(PocketPilotViewModel())
}
