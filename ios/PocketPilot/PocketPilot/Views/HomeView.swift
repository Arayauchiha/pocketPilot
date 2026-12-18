import SwiftUI

struct HomeView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showOnboardingSheet = false
    @State private var onboardingText = "Bhai mahine ka 18k aata hai ghar se, 8k PG rent aur 700 wifi. Goa trip ke liye 3k bachana hai 30 din mein. Raat ko Swiggy pe zyada kharch ho jata hai."
    @State private var selectedKYC: KYCLevel = .fullKYC

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let wallet = viewModel.wallet, let safe = viewModel.safeToSpend {
                        splitVaultCard(wallet: wallet)
                        safeToSpendHero(safe: safe, wallet: wallet)
                        envelopesSection(wallet: wallet, safe: safe)
                    } else if viewModel.isLoading {
                        ProgressView("Connecting to PocketPilot...")
                            .padding(.top, 48)
                    } else {
                        ContentUnavailableView(
                            "Wallet Offline",
                            systemImage: "wifi.exclamationmark",
                            description: Text(viewModel.errorMessage ?? "Start the FastAPI server at \(viewModel.baseURL) and pull to refresh.")
                        )
                    }
                }
                .padding()
            }
            .navigationTitle("PocketPilot")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showOnboardingSheet = true
                    } label: {
                        Label("Hinglish Setup", systemImage: "sparkles")
                    }
                }
            }
            .refreshable {
                await viewModel.refreshState()
            }
            .sheet(isPresented: $showOnboardingSheet) {
                onboardingSheet
            }
        }
    }

    @ViewBuilder
    private func splitVaultCard(wallet: WalletState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Bank Vault", systemImage: "lock.shield.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(CurrencyFormatter.formatINR(paisa: wallet.bankVaultPaisa))
                    .font(.title2.bold())
                Text("Locked for Rent & Bills")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Label("Paytm Wallet", systemImage: "wallet.bifold.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                Text(CurrencyFormatter.formatINR(paisa: wallet.walletBalancePaisa))
                    .font(.title2.bold())
                Text(wallet.kycLevel.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func safeToSpendHero(safe: SafeToSpendSummary, wallet: WalletState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Today's Safe-to-Spend")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(wallet.trustMode.rawValue)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(CurrencyFormatter.formatINR(paisa: safe.dailySafeToSpendPaisa))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                Text("/ day")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            Text("\(CurrencyFormatter.formatINR(paisa: safe.totalSpendablePaisa)) spendable across \(safe.daysRemaining) days (Goal Pocket protected)")
                .font(.caption)
                .foregroundStyle(.secondary)

            if wallet.bankVaultOverflowPaisa > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .foregroundStyle(.green)
                    Text("Bank Vault Overflow: \(CurrencyFormatter.formatINR(paisa: wallet.bankVaultOverflowPaisa)) safely parked")
                        .font(.caption.weight(.medium))
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func envelopesSection(wallet: WalletState, safe: SafeToSpendSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Virtual Envelopes")
                .font(.headline)

            ForEach(EnvelopeName.allCases) { envName in
                let env = wallet.envelope(envName)
                let dailyPace = safe.perEnvelopeDailyPaisa[envName.rawValue] ?? 0
                envelopeRow(env: env, dailyPacePaisa: dailyPace)
            }
        }
    }

    @ViewBuilder
    private func envelopeRow(env: Envelope, dailyPacePaisa: Int) -> some View {
        let isGoal = env.name == .goalPocket
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(env.name.displayName, systemImage: env.name.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isGoal ? .green : .primary)

                if isGoal {
                    Label("Protected", systemImage: "lock.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.green.opacity(0.15), in: Capsule())
                        .foregroundStyle(.green)
                }

                Spacer()

                Text(CurrencyFormatter.formatINR(paisa: env.balancePaisa))
                    .font(.subheadline.bold())
            }

            ProgressView(value: env.progress)
                .tint(isGoal ? .green : .accentColor)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: env.progress)

            HStack {
                Text("Allocated: \(CurrencyFormatter.formatINR(paisa: env.allocatedPaisa))")
                Spacer()
                if isGoal {
                    Text("Never auto-debited")
                } else {
                    Text("\(CurrencyFormatter.formatINR(paisa: dailyPacePaisa))/day")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var onboardingSheet: some View {
        NavigationStack {
            Form {
                Section("KYC Level") {
                    Picker("Wallet KYC", selection: $selectedKYC) {
                        ForEach(KYCLevel.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                }

                Section("Hinglish Allowance Message") {
                    TextEditor(text: $onboardingText)
                        .frame(minHeight: 120)
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Hinglish Onboarding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showOnboardingSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Parse & Split") {
                        Task {
                            let ok = await viewModel.submitOnboarding(
                                rawText: onboardingText,
                                kycLevel: selectedKYC
                            )
                            if ok { showOnboardingSheet = false }
                        }
                    }
                    .disabled(viewModel.isLoading || onboardingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
