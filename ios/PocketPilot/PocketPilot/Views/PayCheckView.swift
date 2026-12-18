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
    @State private var searchText = ""
    @State private var showQRScanner = false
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
            List {
                if let error = viewModel.errorMessage {
                    Section {
                        PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

                Section {
                    Button {
                        showQRScanner = true
                    } label: {
                        HStack(spacing: 12) {
                            PPIconBadge(systemName: "qrcode.viewfinder", tint: PP.accent, size: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scan Paytm Merchant QR")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(PP.ink)
                                Text("Instant AI Reality Check before you enter your UPI PIN")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PP.accent)
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }

                Section("Or check a payment manually") {
                    TextField("Shop name or UPI ID", text: $merchant)
                        .focused($focusedField, equals: .merchant)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .amount }

                    HStack {
                        Text("₹")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(PP.textSecondary)
                        TextField("0", text: $amountText)
                            .keyboardType(.numberPad)
                            .font(.title2.bold())
                            .foregroundStyle(PP.ink)
                            .focused($focusedField, equals: .amount)
                    }

                    Picker("Pay from", selection: $envelope) {
                        ForEach(EnvelopeName.allCases) { name in
                            let bal = viewModel.wallet?.envelope(name).balancePaisa ?? 0
                            Text("\(name.displayName) (\(CurrencyFormatter.formatINR(paisa: bal)))")
                                .tag(name)
                        }
                    }

                    previewRow

                    Button {
                        Task { await runCheck() }
                    } label: {
                        HStack {
                            Spacer()
                            if isChecking {
                                ProgressView().tint(.white)
                            } else {
                                Label(
                                    amountPaisa > 0
                                        ? "Check & pay \(CurrencyFormatter.formatINR(paisa: amountPaisa))"
                                        : "Enter an amount",
                                    systemImage: "checkmark.shield.fill"
                                )
                                .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PP.accent)
                    .disabled(isChecking || amountPaisa <= 0 || merchant.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }

                Section("Recent UPI & Wallet feed") {
                    let filtered = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? viewModel.transactions
                        : viewModel.transactions.filter {
                            $0.merchantName.localizedCaseInsensitiveContains(searchText)
                            || $0.narration.localizedCaseInsensitiveContains(searchText)
                        }
                    if filtered.isEmpty {
                        Text("No matching transactions.")
                            .font(.footnote)
                            .foregroundStyle(PP.textSecondary)
                    } else {
                        ForEach(filtered.prefix(15)) { txn in
                            nativeTransactionRow(txn)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Pay & Check")
            .searchable(text: $searchText, prompt: "Search merchants or UPI IDs")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Scan QR", systemImage: "qrcode.viewfinder") {
                        showQRScanner = true
                    }
                    .tint(PP.accent)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .sheet(isPresented: $showQRScanner) {
                QRScanDemoSheet { qrMerchant, qrRupees, qrEnvelope in
                    merchant = qrMerchant
                    amountText = String(qrRupees)
                    envelope = qrEnvelope
                    Task { await runCheck() }
                }
            }
            .sheet(item: $session) { session in
                RealityCheckSheet(session: session)
            }
            .onChange(of: amountText) { _, newValue in
                let digits = String(newValue.filter(\.isNumber).prefix(7))
                if digits != newValue { amountText = digits }
            }
            .onChange(of: merchant) { _, newName in
                let low = newName.lowercased()
                if low.contains("zomato") || low.contains("swiggy") || low.contains("chai") || low.contains("pizza") {
                    envelope = .food
                } else if low.contains("metro") || low.contains("dmrc") || low.contains("uber") || low.contains("rapido") {
                    envelope = .commute
                } else if low.contains("wifi") || low.contains("kirana") || low.contains("apollo") || low.contains("jio") {
                    envelope = .essentials
                } else if low.contains("snitch") || low.contains("sneaker") || low.contains("concert") || low.contains("myntra") {
                    envelope = .lifestyle
                }
            }
        }
    }

    @ViewBuilder
    private var previewRow: some View {
        if let wallet = viewModel.wallet, amountPaisa > 0 {
            let balance = wallet.envelope(envelope).balancePaisa
            let backups = [EnvelopeName.buffer, .lifestyle]
                .filter { $0 != envelope }
                .reduce(0) { $0 + wallet.envelope($1).balancePaisa }

            if envelope == .goalPocket {
                Label("Comes out of your Goal Pocket.", systemImage: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(PP.warning)
            } else if amountPaisa <= balance {
                Label(
                    "Fits in \(envelope.displayName) · \(CurrencyFormatter.formatINR(paisa: balance - amountPaisa)) left",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(PP.success)
            } else if amountPaisa <= balance + backups {
                Label(
                    "\(CurrencyFormatter.formatINR(paisa: amountPaisa - balance)) over \(envelope.displayName) · backup covers it",
                    systemImage: "arrow.triangle.branch"
                )
                .font(.caption)
                .foregroundStyle(PP.warning)
            } else {
                Label("Exceeds spending envelopes · Reality Check needed", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(PP.danger)
            }
        }
    }

    private func nativeTransactionRow(_ txn: Transaction) -> some View {
        let isCredit = txn.type == "CREDIT"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(String(txn.merchantName.prefix(1)).uppercased())
                    .font(.subheadline.bold())
                    .foregroundStyle(PP.accent)
                    .frame(width: 36, height: 36)
                    .background(PP.blueSoft, in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(txn.merchantName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(PP.ink)
                    Text("MCC \(txn.mcc) · \(txn.rail) · \(String(txn.timestamp.prefix(10)))")
                        .font(.caption2)
                        .foregroundStyle(PP.textSecondary)
                }

                Spacer()

                Text("\(isCredit ? "+" : "")\(CurrencyFormatter.formatINR(paisa: txn.amountPaisa))")
                    .font(.subheadline.bold())
                    .foregroundStyle(isCredit ? PP.success : PP.ink)
            }

            if let cat = viewModel.categorizations[txn.txnId] {
                HStack(spacing: 6) {
                    PPChip(text: cat.envelope.displayName, tint: cat.envelope.tint)
                    Text(cat.reason)
                        .font(.caption2)
                        .foregroundStyle(PP.textSecondary)
                        .lineLimit(2)
                }
                .padding(.leading, 48)
            } else if !isCredit {
                Button {
                    categorizing.insert(txn.txnId)
                    Task {
                        await viewModel.categorize(txnId: txn.txnId)
                        categorizing.remove(txn.txnId)
                    }
                } label: {
                    if categorizing.contains(txn.txnId) {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Ask AI to categorize", systemImage: "sparkles")
                            .font(.caption)
                    }
                }
                .padding(.leading, 48)
            }
        }
        .padding(.vertical, 2)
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
                        PPSectionHeader(title: "Smarter options", trailing: "Tap to apply")
                        ForEach(session.response.realityCheck.options) { option in
                            Button {
                                Task {
                                    isPaying = true
                                    await viewModel.parkCoolOff(
                                        purchaseDesc: session.merchant,
                                        amountPaisa: session.amountPaisa
                                    )
                                    isPaying = false
                                    withAnimation(.snappy) { outcome = .skipped }
                                }
                            } label: {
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
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(PP.textSecondary.opacity(0.6))
                                }
                                .ppCard(padding: 14)
                            }
                            .buttonStyle(.plain)
                            .disabled(isPaying)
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

            if let delayDays = session.response.goalDelayDays,
               let goalName = session.response.delayedGoalName {
                impactRow(
                    label: "Impact on \(goalName)",
                    value: "Delays goal by +\(delayDays) day\(delayDays == 1 ? "" : "s")",
                    tint: PP.danger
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

// MARK: - Paytm QR Demo Scanner Sheet

struct QRScanDemoSheet: View {
    @Environment(\.dismiss) private var dismiss

    var onSelectQR: (String, Int, EnvelopeName) -> Void

    private struct QRDemo: Identifiable {
        let id: String
        let merchant: String
        let vpa: String
        let rupees: Int
        let envelope: EnvelopeName
        let context: String
    }

    private let demos: [QRDemo] = [
        QRDemo(id: "snitch", merchant: "Snitch Apparel", vpa: "snitch@razorpay", rupees: 2400, envelope: .lifestyle, context: "Impulse shopping · Reality Check"),
        QRDemo(id: "kirana", merchant: "Sharma 24x7 Kirana", vpa: "sharmakirana247@paytm", rupees: 140, envelope: .lifestyle, context: "11:18 PM snacks · MCC 5411"),
        QRDemo(id: "zomato", merchant: "Zomato", vpa: "zomato@paytm", rupees: 349, envelope: .food, context: "Late-night food · MCC 5814"),
        QRDemo(id: "metro", merchant: "DMRC Metro Gate", vpa: "dmrc.paytm@paytm", rupees: 50, envelope: .commute, context: "Daily commute · MCC 4111"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(PP.heroGradient)
                        .frame(height: 190)

                    VStack(spacing: 12) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 56, weight: .light))
                            .foregroundStyle(.white)
                        Text("Point at any Paytm Merchant QR")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Tap a demo QR below to run Pilot's live pre-pay check")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .padding(.horizontal, 16)

                List {
                    Section("Tap a Paytm Merchant QR") {
                        ForEach(demos) { item in
                            Button {
                                dismiss()
                                onSelectQR(item.merchant, item.rupees, item.envelope)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(item.envelope.artAssetName)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 40, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.merchant)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(PP.ink)
                                        Text("\(item.vpa) · \(item.context)")
                                            .font(.caption2)
                                            .foregroundStyle(PP.textSecondary)
                                    }

                                    Spacer()

                                    Text("₹\(item.rupees)")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(PP.accent)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .background(PP.background.ignoresSafeArea())
            .navigationTitle("Scan Paytm QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
