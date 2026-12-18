import SwiftUI

struct HomeView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showOnboardingSheet = false

    private let spendingEnvelopes: [EnvelopeName] = [.food, .commute, .essentials, .lifestyle, .buffer]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let wallet = viewModel.wallet, let safe = viewModel.safeToSpend {
                        heroCard(wallet: wallet, safe: safe)
                        quickActions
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
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .background(PP.blueSoft.ignoresSafeArea(edges: .top))
            }
            .refreshable {
                await viewModel.refreshState()
            }
            .safeAreaInset(edge: .bottom) {
                askBar
            }
            .sheet(isPresented: $showOnboardingSheet) {
                AISetupSheet()
            }
        }
    }

    // MARK: - Background & top bar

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

    private var topBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                (Text("Pocket").foregroundStyle(PP.ink) + Text("Pilot").foregroundStyle(PP.blue))
                    .font(.system(.title, design: .rounded, weight: .heavy))
                    .accessibilityLabel("PocketPilot")
                Text("Smart spending on your Paytm Wallet")
                    .font(.footnote)
                    .foregroundStyle(PP.textSecondary)
            }

            Spacer()

            Button {
                showOnboardingSheet = true
            } label: {
                PPIconBadge(systemName: "sparkles", tint: PP.accent, size: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Set up with AI")
        }
        .padding(.top, 8)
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
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: PP.navy.opacity(0.25), radius: 18, x: 0, y: 10)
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

    private var quickActions: some View {
        HStack(alignment: .top, spacing: 4) {
            quickAction(title: "Pay & Check", icon: "qrcode.viewfinder") {
                viewModel.selectedTab = .pay
            }
            quickAction(title: "AI Setup", icon: "sparkles") {
                showOnboardingSheet = true
            }
            quickAction(title: "AI Log", icon: "clock.arrow.circlepath") {
                viewModel.selectedTab = .log
            }
            quickAction(title: "Autopilot", icon: "dial.medium") {
                viewModel.selectedTab = .controls
            }
        }
        .ppCard(padding: 14)
    }

    private func quickAction(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                PPIconBadge(systemName: icon, tint: PP.accent, size: 50)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PP.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - Goal Pocket

    private func goalCard(wallet: WalletState) -> some View {
        let goal = wallet.envelope(.goalPocket)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: "target", tint: PP.success, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Goal Pocket")
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                    Text("Saved for your goal")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }
                Spacer()
                PPChip(text: "Soft-locked", systemImage: "lock.fill", tint: PP.success)
            }

            Text(CurrencyFormatter.formatINR(paisa: goal.balancePaisa))
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(PP.ink)
                .contentTransition(.numericText())

            Label("Never spent automatically. If you dip in, PocketPilot shows a Reality Check first.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard()
        .accessibilityElement(children: .combine)
    }

    // MARK: - Envelopes

    private func envelopesSection(wallet: WalletState, safe: SafeToSpendSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PPSectionHeader(title: "Your envelopes", trailing: "\(safe.daysRemaining) days left")

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                ForEach(spendingEnvelopes) { name in
                    envelopeTile(
                        env: wallet.envelope(name),
                        dailyPacePaisa: safe.perEnvelopeDailyPaisa[name.rawValue] ?? 0
                    )
                }
            }
        }
    }

    private func envelopeTile(env: Envelope, dailyPacePaisa: Int) -> some View {
        let isLow = env.allocatedPaisa > 0 && env.progress < 0.2
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                PPIconBadge(systemName: env.name.symbolName, tint: env.name.tint, size: 36)
                Spacer()
                if isLow {
                    PPChip(text: "Low", tint: PP.warning)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(env.name.displayName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(PP.textSecondary)
                Text(CurrencyFormatter.formatINR(paisa: env.balancePaisa))
                    .font(.title3.bold())
                    .foregroundStyle(PP.ink)
                    .contentTransition(.numericText())
            }

            ProgressView(value: env.progress)
                .tint(env.name.tint)

            Text("\(CurrencyFormatter.formatINR(paisa: dailyPacePaisa)) / day")
                .font(.caption)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard(padding: 14)
        .accessibilityElement(children: .combine)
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

    // MARK: - Ask bar

    private var askBar: some View {
        Button {
            showOnboardingSheet = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .foregroundStyle(PP.accent)
                Text("Tell PocketPilot about your month…")
                    .font(.subheadline)
                    .foregroundStyle(PP.textSecondary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "arrow.up")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(PP.accent, in: Circle())
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(PP.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityLabel("Set up your month with AI")
    }
}

#Preview {
    HomeView()
        .environment(PocketPilotViewModel())
}
