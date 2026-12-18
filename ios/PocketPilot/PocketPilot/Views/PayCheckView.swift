import SwiftUI

struct PayCheckView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    @State private var purchaseDesc: String = "Snitch sneakers"
    @State private var amountRupeesText: String = "2400"
    @State private var selectedEnvelope: EnvelopeName = .lifestyle
    @State private var remainingDays: Int = 13
    @State private var showRealitySheet = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Impulse Purchase Simulator") {
                    TextField("What are you about to buy?", text: $purchaseDesc)
                    HStack {
                        Text("₹")
                            .foregroundStyle(.secondary)
                        TextField("Amount", text: $amountRupeesText)
                            .keyboardType(.numberPad)
                    }
                    Picker("Target Envelope", selection: $selectedEnvelope) {
                        ForEach(EnvelopeName.allCases) { env in
                            Text(env.displayName).tag(env)
                        }
                    }
                    Stepper("Days left in month: \(remainingDays)", value: $remainingDays, in: 1...31)

                    Button {
                        Task {
                            let rupees = Int(amountRupeesText) ?? 0
                            guard rupees > 0 else { return }
                            let res = await viewModel.simulatePurchase(
                                purchaseDesc: purchaseDesc,
                                amountPaisa: rupees * 100,
                                envelope: selectedEnvelope,
                                remainingDays: remainingDays,
                                commit: false
                            )
                            if res != nil {
                                showRealitySheet = true
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if viewModel.isLoading {
                                ProgressView()
                            } else {
                                Label("Run AI Reality Check", systemImage: "brain.head.profile")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(viewModel.isLoading || (Int(amountRupeesText) ?? 0) <= 0)
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Sample Feed — Tap to AI-Categorize") {
                    if viewModel.transactions.isEmpty {
                        Text("No transactions loaded yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.transactions.prefix(12)) { txn in
                            transactionRow(txn)
                        }
                    }
                }
            }
            .navigationTitle("Pay Check")
            .sheet(isPresented: $showRealitySheet) {
                if let sim = viewModel.lastRealityCheck {
                    realityCheckSheet(sim: sim)
                }
            }
        }
    }

    @ViewBuilder
    private func transactionRow(_ txn: Transaction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(txn.merchantName)
                        .font(.subheadline.weight(.medium))
                    Text("MCC \(txn.mcc) • \(txn.rail) • \(txn.timestamp.prefix(16))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(CurrencyFormatter.formatINR(paisa: txn.amountPaisa))
                    .font(.subheadline.bold())
            }

            if let cat = viewModel.categorizations[txn.txnId] {
                HStack(spacing: 6) {
                    Text(cat.envelope.displayName)
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    Text("\(Int(cat.confidence * 100))% — \(cat.reason)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("Categorize with AI") {
                    Task {
                        await viewModel.categorize(txnId: txn.txnId)
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func realityCheckSheet(sim: SimulatePurchaseResponse) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            sim.spendResult.requiresRealityCheck ? "Reality Check Triggered" : "Spend Approved",
                            systemImage: sim.spendResult.requiresRealityCheck ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(sim.spendResult.requiresRealityCheck ? .orange : .green)

                        Text(sim.realityCheck.message)
                            .font(.body)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Deterministic Impact")
                            .font(.subheadline.bold())

                        metricLine("Attempted Spend", CurrencyFormatter.formatINR(paisa: sim.spendResult.amountPaisa))
                        metricLine("Shortfall (Beyond Envelope + Buffer)", CurrencyFormatter.formatINR(paisa: sim.spendResult.shortfallPaisa))
                        metricLine("Current Daily Safe-to-Spend", "\(CurrencyFormatter.formatINR(paisa: sim.safeToSpend.dailySafeToSpendPaisa))/day")

                        let afterSpendable = max(0, sim.safeToSpend.totalSpendablePaisa - sim.spendResult.amountPaisa)
                        let afterDaily = afterSpendable / max(1, sim.safeToSpend.daysRemaining)
                        metricLine("Projected Daily Pace After", "\(CurrencyFormatter.formatINR(paisa: afterDaily))/day")
                        metricLine("Goal Pocket Status", sim.spendResult.requiresRealityCheck ? "Protected (Override Required)" : "Untouched")
                    }
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("AI Options")
                            .font(.subheadline.bold())

                        ForEach(sim.realityCheck.options) { opt in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(opt.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(opt.actionHint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }

                    if sim.spendResult.requiresRealityCheck {
                        Button(role: .destructive) {
                            Task {
                                let rupees = Int(amountRupeesText) ?? 0
                                _ = await viewModel.simulatePurchase(
                                    purchaseDesc: purchaseDesc,
                                    amountPaisa: rupees * 100,
                                    envelope: selectedEnvelope,
                                    remainingDays: remainingDays,
                                    commit: true,
                                    allowRealityCheckOverride: true
                                )
                                showRealitySheet = false
                            }
                        } label: {
                            Text("Override & Pull Shortfall from Goal Pocket")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            Task {
                                let rupees = Int(amountRupeesText) ?? 0
                                _ = await viewModel.simulatePurchase(
                                    purchaseDesc: purchaseDesc,
                                    amountPaisa: rupees * 100,
                                    envelope: selectedEnvelope,
                                    remainingDays: remainingDays,
                                    commit: true
                                )
                                showRealitySheet = false
                            }
                        } label: {
                            Text("Confirm & Record Spend")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
            }
            .navigationTitle("Reality Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showRealitySheet = false }
                }
            }
        }
    }

    private func metricLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.bold())
        }
    }
}
