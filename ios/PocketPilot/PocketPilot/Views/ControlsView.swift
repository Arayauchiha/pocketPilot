import SwiftUI

struct ControlsView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    @State private var topUpRupeesText: String = "2000"
    @State private var topUpEnvelope: EnvelopeName = .food
    @State private var pinVerified: Bool = true

    var body: some View {
        @Bindable var vm = viewModel

        NavigationStack {
            Form {
                if let wallet = viewModel.wallet {
                    Section("Trust Dial") {
                        Picker("Autonomy Level", selection: Binding(
                            get: { wallet.trustMode },
                            set: { newMode in
                                Task { await viewModel.setTrustMode(newMode) }
                            }
                        )) {
                            ForEach(TrustMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(wallet.trustMode.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("RBI PPI KYC Cap (2026)") {
                        HStack {
                            Text("KYC Tier")
                            Spacer()
                            Text(wallet.kycLevel.displayName)
                                .foregroundStyle(.secondary)
                        }
                        let ratio = Double(wallet.walletBalancePaisa) / Double(wallet.kycLevel.capPaisa)
                        ProgressView(value: min(1.0, ratio))
                        HStack {
                            Text("Used: \(CurrencyFormatter.formatINR(paisa: wallet.walletBalancePaisa))")
                            Spacer()
                            Text("Cap: \(CurrencyFormatter.formatINR(paisa: wallet.kycLevel.capPaisa))")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }

                    Section("24-Hour RBI E-Mandate Simulator") {
                        HStack {
                            Text("Top-up ₹ (max ₹15,000/tx)")
                                .font(.caption)
                            Spacer()
                            TextField("2000", text: $topUpRupeesText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 90)
                        }
                        Picker("Target Envelope", selection: $topUpEnvelope) {
                            ForEach(EnvelopeName.allCases) { env in
                                Text(env.displayName).tag(env)
                            }
                        }
                        Toggle("One-Time PIN Verified", isOn: $pinVerified)

                        Button("Schedule UPI Autopay Top-Up") {
                            Task {
                                let rupees = Int(topUpRupeesText) ?? 0
                                guard rupees > 0 else { return }
                                await viewModel.scheduleEMandate(
                                    amountPaisa: rupees * 100,
                                    targetEnvelope: topUpEnvelope,
                                    pinVerified: pinVerified
                                )
                            }
                        }
                        .disabled(viewModel.isLoading)

                        ForEach(wallet.pendingTopups) { mandate in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(mandate.mandateId)
                                        .font(.caption.bold())
                                    Spacer()
                                    Text(mandate.status.rawValue)
                                        .font(.caption2.bold())
                                        .foregroundStyle(mandate.status == .completed ? .green : .orange)
                                }
                                Text("\(CurrencyFormatter.formatINR(paisa: mandate.amountPaisa)) → \(mandate.targetEnvelope.displayName)")
                                    .font(.caption)

                                if mandate.status == .pendingNotice || mandate.status == .executable {
                                    HStack {
                                        Button("Test Early (+1h)") {
                                            Task {
                                                await viewModel.executeEMandate(
                                                    mandateId: mandate.mandateId,
                                                    simulateHoursElapsed: 1
                                                )
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .font(.caption)

                                        Button("Execute (+24h)") {
                                            Task {
                                                await viewModel.executeEMandate(
                                                    mandateId: mandate.mandateId,
                                                    simulateHoursElapsed: 24
                                                )
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .font(.caption)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                Section("Backend Connection") {
                    TextField("Base URL", text: $vm.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    Button("Reconnect & Refresh") {
                        Task { await viewModel.loadInitialData() }
                    }
                }

                if let banner = viewModel.statusBanner {
                    Section {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Controls")
        }
    }
}
