import SwiftUI

struct HomeView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showOnboardingSheet = false
    @State private var showGoalSheet = false
    @State private var selectedEnvelope: EnvelopeName?
    @State private var showOnboardingSummary = true

    private let spendingEnvelopes: [EnvelopeName] = [.food, .commute, .essentials, .lifestyle, .buffer]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    (Text("Pocket").foregroundStyle(PP.ink) + Text("Pilot").foregroundStyle(PP.blue))
                        .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                        .accessibilityLabel("PocketPilot")

                    if let wallet = viewModel.wallet, let safe = viewModel.safeToSpend {
                        heroCard(wallet: wallet, safe: safe)
                        onboardingSummaryBanner
                        pilotNudgePill
                        goalCard(wallet: wallet)
                        envelopesSection(wallet: wallet, safe: safe)
                        pendingTopupsSection(wallet: wallet)
                    } else if viewModel.isLoading {
                        loadingState
                    } else {
                        offlineState
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(reduceMotion ? nil : .snappy, value: viewModel.wallet?.walletBalancePaisa)
            }
            .background(backgroundView)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("AI Setup", systemImage: "sparkles") {
                        showOnboardingSheet = true
                    }
                    .tint(PP.accent)
                }
            }
            .refreshable {
                await viewModel.refreshState()
            }
            .sheet(isPresented: $showOnboardingSheet) {
                AISetupSheet()
            }
            .sheet(isPresented: $showGoalSheet) {
                GoalSheet()
            }
            .navigationDestination(for: String.self) { goalId in
                GoalDetailView(goalId: goalId)
            }
            .sheet(item: $selectedEnvelope) { envName in
                if let wallet = viewModel.wallet, let safe = viewModel.safeToSpend {
                    envelopeDetailSheet(
                        env: wallet.envelope(envName),
                        dailyPacePaisa: safe.perEnvelopeDailyPaisa[envName.rawValue] ?? 0
                    )
                }
            }
        }
    }

    // MARK: - Background

    private var backgroundView: some View {
        ZStack(alignment: .top) {
            PP.background
            LinearGradient(
                colors: [PP.blueSoft, PP.background],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 360)
        }
        .ignoresSafeArea()
    }

    // MARK: - Hero

    private func heroCard(wallet: WalletState, safe: SafeToSpendSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Safe to spend today", systemImage: "sun.max.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: wallet.trustMode.symbolName)
                    Text(wallet.trustMode.displayName)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.16), in: Capsule())
                .accessibilityLabel("Trust mode: \(wallet.trustMode.displayName)")
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(CurrencyFormatter.formatINR(paisa: safe.dailySafeToSpendPaisa))
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("/ day")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }

            Text("\(CurrencyFormatter.formatINR(paisa: safe.totalSpendablePaisa)) left for the next \(safe.daysRemaining) days · Goal Pocket untouched")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))

            Rectangle()
                .fill(.white.opacity(0.18))
                .frame(height: 1)

            HStack(spacing: 0) {
                heroStat(
                    icon: "lock.fill",
                    title: "Bank Vault",
                    value: wallet.bankVaultPaisa,
                    caption: "Locked for bills"
                )
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 1, height: 48)
                    .padding(.horizontal, 12)
                heroStat(
                    icon: "wallet.bifold.fill",
                    title: "Paytm Wallet",
                    value: wallet.walletBalancePaisa,
                    caption: wallet.kycLevel.shortName
                )
            }

            if wallet.bankVaultOverflowPaisa > 0 {
                Label(
                    "\(CurrencyFormatter.formatINR(paisa: wallet.bankVaultOverflowPaisa)) of goal savings parked safely in your bank",
                    systemImage: "arrow.down.to.line.circle.fill"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .background {
            ZStack {
                PP.heroGradient
                Circle()
                    .fill(PP.blue.opacity(0.45))
                    .frame(width: 240, height: 240)
                    .blur(radius: 60)
                    .offset(x: 140, y: -110)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: PP.navy.opacity(0.12), radius: 12, x: 0, y: 4)
    }

    private func heroStat(icon: String, title: String, value: Int, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(CurrencyFormatter.formatINR(paisa: value))
                .font(.title3.bold())
                .contentTransition(.numericText())
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Quick actions

    // MARK: - Onboarding Summary Banner

    @ViewBuilder
    private var onboardingSummaryBanner: some View {
        if showOnboardingSummary, let plan = viewModel.lastOnboardingPlan {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("What Pilot just set up", systemImage: "sparkles")
                        .font(.caption.bold())
                        .foregroundStyle(PP.accent)
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut) {
                            showOnboardingSummary = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(PP.textSecondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }

                Text(plan.reasoningSummary)
                    .font(.caption)
                    .foregroundStyle(PP.ink)

                if let findings = plan.patternFindings, !findings.isEmpty {
                    ForEach(findings.prefix(2), id: \.self) { line in
                        Label(line, systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(PP.textSecondary)
                    }
                }
            }
            .ppCard(padding: 14)
        }
    }

    // MARK: - Pilot Mascot Nudge Pill

    private var pilotNudgePill: some View {
        Button {
            viewModel.selectedTab = .pilot
        } label: {
            HStack(spacing: 10) {
                Image("PilotMascot")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 32, height: 32)
                    .clipShape(Circle())

                Text(viewModel.spendPulse?.headline ?? "Ask Pilot AI about your 30-day spends")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PP.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(PP.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(PP.accent.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Goal Pocket

    private func goalCard(wallet: WalletState) -> some View {
        let goal = wallet.envelope(.goalPocket)
        let activeGoals = wallet.goals ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image("GoalVaultArt")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Goal Pocket")
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                    Text("Saved for your goals")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }
                Spacer()
                Button {
                    showGoalSheet = true
                } label: {
                    PPChip(text: "Add goal", systemImage: "plus", tint: PP.accent)
                }
                .buttonStyle(.plain)
            }

            Text(CurrencyFormatter.formatINR(paisa: goal.balancePaisa))
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(PP.ink)
                .contentTransition(.numericText())

            if !activeGoals.isEmpty {
                VStack(spacing: 10) {
                    ForEach(activeGoals) { item in
                        NavigationLink(value: item.goalId) {
                            let pct = Int((item.progress * 100).rounded())
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(PP.ink)
                                    Spacer()
                                    Text("\(pct)% · \(CurrencyFormatter.formatINR(paisa: item.savedPaisa)) / \(CurrencyFormatter.formatINR(paisa: item.targetAmountPaisa))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.savedPaisa >= item.targetAmountPaisa ? PP.success : PP.textSecondary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(PP.textSecondary.opacity(0.6))
                                }
                                ProgressView(value: item.progress)
                                    .tint(PP.success)
                                HStack {
                                    Label(item.targetDate, systemImage: "calendar")
                                    Spacer()
                                    if item.savedPaisa >= item.targetAmountPaisa {
                                        Text("Goal reached!")
                                            .foregroundStyle(PP.success)
                                    } else {
                                        Text("Save \(CurrencyFormatter.formatINR(paisa: item.dailySavingNeededPaisa))/day")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(PP.textSecondary)
                            }
                            .padding(10)
                            .background(PP.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Label("Never spent automatically. If you dip in, PocketPilot shows a Reality Check first.", systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard()
    }

    // MARK: - Envelopes (Compact, Apple-style tappable grouped card)

    private func envelopesSection(wallet: WalletState, safe: SafeToSpendSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PPSectionHeader(title: "Spending envelopes", trailing: "\(safe.daysRemaining) days left")

            VStack(spacing: 0) {
                ForEach(Array(spendingEnvelopes.enumerated()), id: \.element.id) { index, name in
                    envelopeRow(
                        env: wallet.envelope(name),
                        dailyPacePaisa: safe.perEnvelopeDailyPaisa[name.rawValue] ?? 0
                    )
                    if index < spendingEnvelopes.count - 1 {
                        Divider()
                            .padding(.leading, 64)
                    }
                }
            }
            .ppCard(padding: 0)
        }
    }

    private func envelopeRow(env: Envelope, dailyPacePaisa: Int) -> some View {
        let isLow = env.allocatedPaisa > 0 && env.progress < 0.2
        return Button {
            selectedEnvelope = env.name
        } label: {
            HStack(spacing: 12) {
                Image(env.name.artAssetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(env.name.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)
                        if isLow {
                            Text("Low")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(PP.warning.opacity(0.15), in: Capsule())
                                .foregroundStyle(PP.warning)
                        }
                    }

                    ProgressView(value: env.progress)
                        .tint(env.name.tint)

                    Text("\(CurrencyFormatter.formatINR(paisa: dailyPacePaisa))/day left")
                        .font(.caption2)
                        .foregroundStyle(PP.textSecondary)
                }

                Spacer(minLength: 8)

                Text(CurrencyFormatter.formatINR(paisa: env.balancePaisa))
                    .font(.subheadline.bold())
                    .foregroundStyle(PP.ink)
                    .contentTransition(.numericText())

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PP.textSecondary.opacity(0.6))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func envelopeDetailSheet(env: Envelope, dailyPacePaisa: Int) -> some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(env.name.artAssetName)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(CurrencyFormatter.formatINR(paisa: env.balancePaisa))
                                .font(.title2.bold())
                                .foregroundStyle(PP.ink)
                            Text("of \(CurrencyFormatter.formatINR(paisa: env.allocatedPaisa)) allocated · \(CurrencyFormatter.formatINR(paisa: dailyPacePaisa))/day")
                                .font(.caption)
                                .foregroundStyle(PP.textSecondary)
                        }
                    }
                    .padding(.vertical, 4)

                    ProgressView(value: env.progress)
                        .tint(env.name.tint)
                }

                Section("Actions") {
                    Button {
                        selectedEnvelope = nil
                        viewModel.selectedTab = .pay
                    } label: {
                        Label("Check a payment from \(env.name.displayName)", systemImage: "qrcode.viewfinder")
                    }

                    Button {
                        let name = env.name.displayName
                        selectedEnvelope = nil
                        viewModel.selectedTab = .pilot
                        Task {
                            await viewModel.sendChatMessage("How is my \(name) envelope looking for this month?")
                        }
                    } label: {
                        Label("Ask Pilot AI about \(env.name.displayName)", systemImage: "sparkles")
                    }
                }
            }
            .navigationTitle(env.name.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { selectedEnvelope = nil }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Scheduled reloads

    @ViewBuilder
    private func pendingTopupsSection(wallet: WalletState) -> some View {
        let pending = wallet.pendingTopups.filter { $0.status == .pendingNotice || $0.status == .executable }
        if !pending.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                PPSectionHeader(title: "Upcoming wallet reloads")
                ForEach(pending) { mandate in
                    HStack(spacing: 12) {
                        PPIconBadge(systemName: "calendar.badge.clock", tint: PP.accent, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(CurrencyFormatter.formatINR(paisa: mandate.amountPaisa)) to \(mandate.targetEnvelope.displayName)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PP.ink)
                            Text(debitCaption(mandate))
                                .font(.caption)
                                .foregroundStyle(PP.textSecondary)
                        }
                        Spacer()
                    }
                    .ppCard(padding: 14)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func debitCaption(_ mandate: EMandateTopUp) -> String {
        guard let date = PPDate.parse(mandate.scheduledDebitAt) else {
            return "24-hour notice sent"
        }
        return "24-hour notice sent · debits \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    // MARK: - Loading / offline

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Connecting to PocketPilot…")
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var offlineState: some View {
        VStack(spacing: 14) {
            PPIconBadge(systemName: "wifi.exclamationmark", tint: PP.warning, size: 56)
            Text("Can't reach PocketPilot")
                .font(.headline)
                .foregroundStyle(PP.ink)
            Text(viewModel.errorMessage ?? "Start the backend at \(viewModel.baseURL), then try again.")
                .font(.footnote)
                .foregroundStyle(PP.textSecondary)
                .multilineTextAlignment(.center)
            Button("Try again") {
                Task { await viewModel.loadInitialData() }
            }
            .buttonStyle(PPPrimaryButtonStyle())
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .ppCard(padding: 24)
        .padding(.top, 24)
    }
}

#Preview {
    HomeView()
        .environment(PocketPilotViewModel())
}
