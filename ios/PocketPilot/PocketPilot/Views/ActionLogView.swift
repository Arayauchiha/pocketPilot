import SwiftUI

struct ActionLogView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var undoingId: String?
    @State private var toast: String?
    @State private var pendingUndoEntry: ActionLogEntry?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error = viewModel.errorMessage {
                        PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                    }

                    if let wallet = viewModel.wallet {
                        summaryCard(wallet: wallet)
                        upcomingSection(wallet: wallet)
                        if wallet.actionLog.isEmpty {
                            emptyState
                        } else {
                            timeline(entries: wallet.actionLog)
                        }
                    } else {
                        ProgressView("Loading your log…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(PP.background.ignoresSafeArea())
            .navigationTitle("AI Log")
            .safeAreaInset(edge: .bottom) {
                if let toast {
                    Label(toast, systemImage: "arrow.uturn.backward.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PP.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(PP.hairline, lineWidth: 0.5))
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .refreshable {
                await viewModel.refreshState()
            }
            .confirmationDialog(
                "Undo this move?",
                isPresented: Binding(
                    get: { pendingUndoEntry != nil },
                    set: { if !$0 { pendingUndoEntry = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingUndoEntry
            ) { entry in
                Button("Undo Move", role: .destructive) {
                    Task { await undo(entry) }
                }
                Button("Cancel", role: .cancel) {
                    pendingUndoEntry = nil
                }
            } message: { entry in
                Text("\(entry.description). Money will be returned exactly where it came from.")
            }
        }
    }

    // MARK: - Summary

    private func summaryCard(wallet: WalletState) -> some View {
        let total = wallet.actionLog.filter { $0.actionType != "REVERT" }.count
        let undone = wallet.actionLog.filter(\.reverted).count
        return HStack(spacing: 0) {
            summaryStat(value: "\(total)", label: "Actions")
            divider
            summaryStat(value: "\(undone)", label: "Undone")
            divider
            VStack(spacing: 4) {
                Image(systemName: wallet.trustMode.symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(PP.accent)
                Text(wallet.trustMode.displayName)
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Trust mode \(wallet.trustMode.displayName)")
        }
        .ppCard(padding: 16)
    }

    private var divider: some View {
        Rectangle()
            .fill(PP.hairline)
            .frame(width: 1, height: 36)
    }

    private func summaryStat(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(PP.ink)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(PP.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Upcoming reloads (RBI 24-hour pre-debit notice)

    @ViewBuilder
    private func upcomingSection(wallet: WalletState) -> some View {
        let pending = wallet.pendingTopups.filter { $0.status == .pendingNotice || $0.status == .executable }
        if !pending.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                PPSectionHeader(title: "Coming up")
                ForEach(pending) { mandate in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            PPIconBadge(systemName: "calendar.badge.clock", tint: PP.accent, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Wallet reload of \(CurrencyFormatter.formatINR(paisa: mandate.amountPaisa))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(PP.ink)
                                Text("Into \(mandate.targetEnvelope.displayName) via UPI AutoPay")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                            }
                            Spacer()
                        }
                        HStack(spacing: 6) {
                            PPChip(text: "RBI 24-hour notice sent", systemImage: "bell.badge.fill", tint: PP.warning)
                            if let date = PPDate.parse(mandate.scheduledDebitAt) {
                                Text("Debits \(date.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                            }
                        }
                    }
                    .ppCard(padding: 14)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Timeline

    private func timeline(entries: [ActionLogEntry]) -> some View {
        let groups = groupedByDay(entries.reversed())
        return VStack(alignment: .leading, spacing: 20) {
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 12) {
                    PPSectionHeader(title: group.title)
                    VStack(spacing: 0) {
                        ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                            timelineRow(entry, isLast: index == group.entries.count - 1)
                        }
                    }
                }
            }
        }
    }

    private struct DayGroup {
        let title: String
        let entries: [ActionLogEntry]
    }

    private func groupedByDay(_ entries: [ActionLogEntry]) -> [DayGroup] {
        let calendar = Calendar.current
        var order: [String] = []
        var buckets: [String: [ActionLogEntry]] = [:]
        for entry in entries {
            let title: String
            if let date = PPDate.parse(entry.timestamp) {
                if calendar.isDateInToday(date) {
                    title = "Today"
                } else if calendar.isDateInYesterday(date) {
                    title = "Yesterday"
                } else {
                    title = date.formatted(.dateTime.weekday(.wide).day().month(.wide))
                }
            } else {
                title = "Earlier"
            }
            if buckets[title] == nil { order.append(title) }
            buckets[title, default: []].append(entry)
        }
        return order.map { DayGroup(title: $0, entries: buckets[$0] ?? []) }
    }

    private func timelineRow(_ entry: ActionLogEntry, isLast: Bool) -> some View {
        let style = EntryStyle(entry)
        return HStack(alignment: .top, spacing: 12) {
            PPIconBadge(systemName: style.icon, tint: entry.reverted ? PP.textSecondary : style.tint, size: 36)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(style.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PP.ink)
                        .strikethrough(entry.reverted, color: PP.textSecondary)
                    Spacer(minLength: 8)
                    if let date = PPDate.parse(entry.timestamp) {
                        Text(date.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(PP.textSecondary)
                    }
                }

                Text(style.why)
                    .font(.footnote)
                    .foregroundStyle(PP.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !entry.deltasPaisa.isEmpty {
                    moneyMoves(entry.deltasPaisa)
                }

                HStack(spacing: 8) {
                    PPChip(text: entry.trustMode.displayName, systemImage: entry.trustMode.symbolName, tint: PP.accent)
                    if entry.actionType == "TOPUP_SCHEDULED" {
                        PPChip(text: "24h notice", systemImage: "bell.badge.fill", tint: PP.warning)
                    }
                    Spacer()
                    trailingAction(entry)
                }
            }
            .ppCard(padding: 14)
            .opacity(entry.reverted ? 0.7 : 1)
            .padding(.bottom, isLast ? 0 : 12)
        }
        .background(alignment: .topLeading) {
            if !isLast {
                Rectangle()
                    .fill(PP.hairline)
                    .frame(width: 2)
                    .padding(.top, 40)
                    .padding(.leading, 17)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func trailingAction(_ entry: ActionLogEntry) -> some View {
        if entry.reverted {
            PPChip(text: "Undone", systemImage: "arrow.uturn.backward", tint: PP.textSecondary)
        } else if entry.reversible {
            if undoingId == entry.actionId {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    pendingUndoEntry = entry
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                        .background(PP.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(undoingId != nil)
                .accessibilityLabel("Undo \(EntryStyle(entry).title)")
            }
        }
    }

    private func moneyMoves(_ deltas: [String: Int]) -> some View {
        let sorted = deltas.sorted { lhs, rhs in
            if (lhs.value < 0) != (rhs.value < 0) { return lhs.value < 0 }
            return lhs.key < rhs.key
        }
        return FlowLayout(spacing: 6) {
            ForEach(sorted, id: \.key) { item in
                let positive = item.value > 0
                Text("\(Self.accountName(item.key)) \(positive ? "+" : "−")\(CurrencyFormatter.formatINR(paisa: abs(item.value)))")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(positive ? PP.success : PP.ink)
                    .background(
                        (positive ? PP.success : PP.textSecondary).opacity(0.1),
                        in: Capsule()
                    )
            }
        }
    }

    static func accountName(_ key: String) -> String {
        switch key {
        case "BANK_VAULT": return "Bank Vault"
        case "BANK_VAULT_OVERFLOW": return "Bank savings"
        default: return EnvelopeName(rawValue: key)?.displayName ?? key.capitalized
        }
    }

    private func undo(_ entry: ActionLogEntry) async {
        undoingId = entry.actionId
        await viewModel.revertAction(actionId: entry.actionId)
        undoingId = nil
        if viewModel.errorMessage == nil {
            showToast("Undone · balances restored")
        }
    }

    private func showToast(_ text: String) {
        withAnimation(reduceMotion ? nil : .snappy) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(reduceMotion ? nil : .snappy) { toast = nil }
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 12) {
            PPIconBadge(systemName: "clock.arrow.circlepath", tint: PP.accent, size: 56)
            Text("Nothing here yet")
                .font(.headline)
                .foregroundStyle(PP.ink)
            Text("Payments, envelope moves and wallet reloads will show up here, each with an Undo button.")
                .font(.footnote)
                .foregroundStyle(PP.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .ppCard(padding: 24)
    }
}

// MARK: - Plain-English styling per action type

private struct EntryStyle {
    let title: String
    let why: String
    let icon: String
    let tint: Color

    init(_ entry: ActionLogEntry) {
        let detail = entry.description
        switch entry.actionType {
        case "ONBOARDING_ALLOCATION":
            title = "Set up your envelopes"
            why = "Split your money into envelopes so daily spending stays separate from your bills and goal."
            icon = "square.grid.2x2.fill"
            tint = PP.accent
        case "SPEND":
            title = "Paid \(detail)"
            why = "Taken from the envelope you picked."
            icon = "indianrupeesign.circle.fill"
            tint = PP.ink
        case "SPILLOVER_TRANSFER":
            title = "Covered a shortfall"
            why = "Your envelope ran short, so PocketPilot borrowed from Buffer or Lifestyle instead of touching your Goal Pocket."
            icon = "arrow.triangle.branch"
            tint = PP.warning
        case "REALITY_CHECK_OVERRIDE":
            title = "Paid anyway: \(detail)"
            why = "You chose to pay after a Reality Check, so part of this came from your Goal Pocket."
            icon = "hand.raised.fill"
            tint = PP.warning
        case "INTERNAL_SHIFT":
            title = "Moved money between envelopes"
            why = "An instant move inside your wallet. No bank debit involved."
            icon = "arrow.left.arrow.right"
            tint = PP.accent
        case "TOPUP_SCHEDULED":
            title = "Scheduled a wallet reload"
            why = "Set up a UPI AutoPay top-up. As RBI requires, you got a notice 24 hours before the bank is debited."
            icon = "calendar.badge.clock"
            tint = PP.accent
        case "TOPUP_EXECUTED":
            title = "Wallet reloaded from bank"
            why = "Your scheduled UPI AutoPay top-up went through after the 24-hour notice."
            icon = "arrow.down.circle.fill"
            tint = PP.success
        case "TOPUP_SKIPPED":
            title = "Skipped a wallet reload"
            why = "You opted out after the 24-hour notice, so nothing was taken from your bank."
            icon = "forward.end.circle.fill"
            tint = PP.textSecondary
        case "MANDATE_SETTINGS_CHANGED":
            title = "Changed AutoPay settings"
            why = "\(detail)."
            icon = "slider.horizontal.3"
            tint = PP.accent
        case "GOAL_OVERFLOW_ROUTED":
            title = "Parked goal savings in bank"
            why = "This would have gone over your wallet's KYC limit, so it's kept safely in your bank instead."
            icon = "building.columns.fill"
            tint = PP.success
        case "GOAL_CREATED":
            title = "Added a savings goal"
            why = detail
            icon = "target"
            tint = PP.success
        case "COOL_OFF_PARKED":
            title = "Skipped & saved"
            why = detail
            icon = "leaf.fill"
            tint = PP.success
        case "DPDP_CONSENT_UPDATED":
            title = "Updated data consent"
            why = detail
            icon = "hand.raised.shield.fill"
            tint = PP.accent
        case "REVERT":
            let undoneWhat = detail.split(separator: ":", maxSplits: 1).last
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            title = undoneWhat.isEmpty ? "Undid an action" : "Undid: \(undoneWhat)"
            why = "Money went back exactly where it came from."
            icon = "arrow.uturn.backward.circle.fill"
            tint = PP.textSecondary
        default:
            title = entry.actionType.replacingOccurrences(of: "_", with: " ").capitalized
            why = detail
            icon = "sparkles"
            tint = PP.accent
        }
    }
}

// MARK: - Wrapping layout for money-move pills

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#Preview {
    ActionLogView()
        .environment(PocketPilotViewModel())
}
