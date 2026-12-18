import SwiftUI

/// Clean goal creation sheet with quick presets and a graphical calendar date picker.
struct GoalSheet: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var targetRupeesText: String = "50000"
    @State private var initialDepositText: String = "0"
    @State private var targetDate: Date = Calendar.current.date(byAdding: .day, value: 60, to: Date()) ?? Date()

    private let presets: [(label: String, rupees: String, days: Int)] = [
        ("PS5", "50000", 90),
        ("Goa Trip", "12000", 45),
        ("Emergency Fund", "15000", 60),
        ("Headphones", "4000", 30),
    ]

    private var targetPaisa: Int { (Int(targetRupeesText) ?? 0) * 100 }
    private var depositPaisa: Int { (Int(initialDepositText) ?? 0) * 100 }

    private var daysUntilTarget: Int {
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.startOfDay(for: targetDate)
        return max(1, Calendar.current.dateComponents([.day], from: start, to: end).day ?? 1)
    }

    private var dailySavingPaisa: Int {
        max(0, targetPaisa - depositPaisa) / daysUntilTarget
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quick ideas")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(presets, id: \.label) { preset in
                                    Button {
                                        name = preset.label
                                        targetRupeesText = preset.rupees
                                        targetDate = Calendar.current.date(
                                            byAdding: .day, value: preset.days, to: Date()
                                        ) ?? Date()
                                    } label: {
                                        PPChip(text: preset.label, systemImage: "target", tint: PP.success)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Goal details")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)

                        TextField("Goal name (e.g. PS5, Goa Trip)", text: $name)
                            .textFieldStyle(.plain)
                            .padding(14)
                            .background(PP.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(PP.hairline))

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Target (₹)")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                                TextField("50000", text: $targetRupeesText)
                                    .keyboardType(.numberPad)
                                    .padding(12)
                                    .background(PP.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(PP.hairline))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Start with (₹)")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                                TextField("0", text: $initialDepositText)
                                    .keyboardType(.numberPad)
                                    .padding(12)
                                    .background(PP.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(PP.hairline))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pick your target date")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)

                        DatePicker(
                            "Target date",
                            selection: $targetDate,
                            in: (Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())...,
                            displayedComponents: .date
                        )
                        .datePickerStyle(.graphical)
                        .padding(8)
                        .background(PP.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(PP.hairline))
                    }

                    if targetPaisa > 0 {
                        HStack(spacing: 12) {
                            PPIconBadge(systemName: "calendar.badge.clock", tint: PP.success, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Save \(CurrencyFormatter.formatINR(paisa: dailySavingPaisa))/day")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(PP.ink)
                                Text("\(daysUntilTarget) days left · Excess above KYC cap routes safely to Bank Vault")
                                    .font(.caption)
                                    .foregroundStyle(PP.textSecondary)
                            }
                        }
                        .ppCard(padding: 14)
                    }
                }
                .padding(20)
            }
            .background(PP.background)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let error = viewModel.errorMessage {
                        PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                    }
                    Button {
                        Task {
                            let ok = await viewModel.addGoal(
                                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                targetAmountPaisa: targetPaisa,
                                targetDate: targetDate,
                                initialDepositPaisa: depositPaisa
                            )
                            if ok { dismiss() }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if viewModel.isLoading { ProgressView().tint(.white) }
                            Text(viewModel.isLoading ? "Saving goal…" : "Add goal")
                        }
                    }
                    .buttonStyle(PPPrimaryButtonStyle())
                    .disabled(
                        viewModel.isLoading
                        || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || targetPaisa <= 0
                    )
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("New Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { viewModel.errorMessage = nil }
        }
    }
}

/// Sheet to add funds to an existing goal from a spending envelope or Bank Vault.
struct FundGoalSheet: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    let goal: GoalItem

    @State private var amountText: String = "500"
    @State private var useBankVault: Bool = false
    @State private var sourceEnvelope: EnvelopeName = .lifestyle

    private let quickAmounts = [200, 500, 1000]
    private let fundingEnvelopes: [EnvelopeName] = [.lifestyle, .buffer, .food]

    private var amountPaisa: Int { (Int(amountText) ?? 0) * 100 }
    private var remainingPaisa: Int { max(0, goal.targetAmountPaisa - goal.savedPaisa) }
    private var exceedsRemaining: Bool { amountPaisa > remainingPaisa }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image("GoalVaultArt")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(goal.name)
                                .font(.headline)
                                .foregroundStyle(PP.ink)
                            Text("\(CurrencyFormatter.formatINR(paisa: goal.savedPaisa)) of \(CurrencyFormatter.formatINR(paisa: goal.targetAmountPaisa)) saved")
                                .font(.caption)
                                .foregroundStyle(PP.textSecondary)
                        }
                    }
                }

                Section("Contribution") {
                    HStack {
                        Text("₹")
                            .foregroundStyle(PP.textSecondary)
                        TextField("500", text: $amountText)
                            .keyboardType(.numberPad)
                    }
                    Text("Remaining needed: \(CurrencyFormatter.formatINR(paisa: remainingPaisa))")
                        .font(.caption)
                        .foregroundStyle(exceedsRemaining ? PP.danger : PP.textSecondary)
                    HStack(spacing: 8) {
                        ForEach(quickAmounts, id: \.self) { amt in
                            Button("₹\(amt)") {
                                amountText = String(min(amt, remainingPaisa / 100))
                            }
                            .buttonStyle(.bordered)
                            .tint(PP.accent)
                            .disabled(remainingPaisa == 0)
                        }
                    }
                }

                Section("Source") {
                    Toggle("Pull from Bank Vault", isOn: $useBankVault)
                    if !useBankVault {
                        Picker("Envelope", selection: $sourceEnvelope) {
                            ForEach(fundingEnvelopes) { env in
                                let bal = viewModel.wallet?.envelope(env).balancePaisa ?? 0
                                Text("\(env.displayName) (\(CurrencyFormatter.formatINR(paisa: bal)))").tag(env)
                            }
                        }
                    }
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(PP.danger)
                    }
                }
            }
            .navigationTitle("Fund Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add ₹") {
                        Task {
                            let ok = await viewModel.fundGoal(
                                goalId: goal.goalId,
                                amountPaisa: amountPaisa,
                                sourceEnvelope: useBankVault ? nil : sourceEnvelope
                            )
                            if ok { dismiss() }
                        }
                    }
                    .disabled(viewModel.isLoading || amountPaisa <= 0 || exceedsRemaining)
                }
            }
            .onAppear { viewModel.errorMessage = nil }
        }
        .presentationDetents([.medium, .large])
    }
}
