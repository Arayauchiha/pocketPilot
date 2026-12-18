import SwiftUI

/// The "Tell us about your month" sheet. Used on the welcome screen (first run)
/// and from Home (to rebuild the plan later).
struct AISetupSheet: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    /// Called after the backend has built the plan.
    var onComplete: () -> Void = {}

    @State private var text = ""
    @State private var kyc: KYCLevel = .fullKYC
    @State private var analyzeHistory: Bool = true
    @State private var showPlanReview: Bool = false
    @State private var speech = SpeechRecognizer()
    @FocusState private var editorFocused: Bool

    static let exampleMessage = "Ghar se har mahine 18k aata hai. 8k PG rent aur 700 wifi fixed hai. Metro pe roz ~80 lagta hai. Raat ko Swiggy pe zyada kharch ho jata hai. Goa trip ke liye 30 din mein 3k bachana hai."

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        PPIconBadge(systemName: "sparkles", tint: PP.accent, size: 56)
                        Text("Tell us about your month")
                            .font(.title2.bold())
                            .foregroundStyle(PP.ink)
                        Text("Type it like you'd text a friend. Hinglish is fine. AI reads your message, then PocketPilot's engine does all the maths.")
                            .font(.subheadline)
                            .foregroundStyle(PP.textSecondary)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Try to mention")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)
                        FlowLayout(spacing: 8) {
                            ForEach(SetupTopic.all) { topic in
                                PPChip(text: topic.short, systemImage: topic.icon, tint: topic.tint)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Your message")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PP.ink)
                            Spacer()
                            Button {
                                speech.toggleRecording(baseURL: viewModel.baseURL) { spoken in
                                    text = spoken
                                }
                            } label: {
                                if speech.isTranscribing {
                                    HStack(spacing: 4) {
                                        ProgressView().controlSize(.mini)
                                        Text("Transcribing…")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(PP.accent.opacity(0.14), in: Capsule())
                                    .foregroundStyle(PP.accent)
                                } else {
                                    Label(
                                        speech.isRecording ? "Stop" : "Speak",
                                        systemImage: speech.isRecording ? "mic.fill" : "mic"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        (speech.isRecording ? PP.danger : PP.accent).opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(speech.isRecording ? PP.danger : PP.accent)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(speech.isTranscribing)

                            if trimmed.isEmpty && !speech.isRecording {
                                Button("Example") { text = Self.exampleMessage }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PP.accent)
                            }
                        }
                        if speech.isRecording {
                            HStack(spacing: 8) {
                                Image(systemName: "waveform")
                                    .foregroundStyle(PP.danger)
                                    .symbolEffect(.variableColor.iterative, isActive: speech.isRecording)
                                Text("Listening… tap Stop when you're done speaking")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(PP.ink)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(PP.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else if speech.isTranscribing {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Transcribing Hinglish with Gemini…")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(PP.accent)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(PP.blueSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if let speechErr = speech.errorMessage {
                            Text(speechErr)
                                .font(.caption2)
                                .foregroundStyle(PP.danger)
                        }
                        ZStack(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("e.g. I get ₹18k a month from home, rent is ₹8k…")
                                    .foregroundStyle(PP.textSecondary.opacity(0.7))
                                    .padding(.horizontal, 17)
                                    .padding(.vertical, 20)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $text)
                                .focused($editorFocused)
                                .font(.body)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 160)
                                .padding(12)
                                .accessibilityLabel("Your message about your month")
                        }
                        .background(PP.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(editorFocused ? PP.accent : PP.hairline, lineWidth: editorFocused ? 1.5 : 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Wallet KYC")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PP.ink)
                        Picker("Wallet KYC", selection: $kyc) {
                            Text("Min-KYC · ₹10k").tag(KYCLevel.minKYC)
                            Text("Full-KYC · ₹2L").tag(KYCLevel.fullKYC)
                        }
                        .pickerStyle(.segmented)
                    }

                    Toggle(isOn: $analyzeHistory) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Analyze my last 30 days of UPI history")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PP.ink)
                            Text("DPDP Act compliant: read-only ReBIT AA fetch, revocable anytime in Rules.")
                                .font(.caption)
                                .foregroundStyle(PP.textSecondary)
                        }
                    }
                    .tint(PP.accent)
                    .ppCard(padding: 14)

                    Label("Your message is sent to our AI only to build this plan.", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)

                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(PP.background)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                if let error = viewModel.errorMessage {
                    PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                }
                Button {
                    speech.stopRecording()
                    editorFocused = false
                    Task {
                        let ok = await viewModel.submitOnboarding(
                            rawText: trimmed,
                            kycLevel: kyc,
                            analyzeHistory: analyzeHistory
                        )
                        if ok {
                            showPlanReview = true
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if viewModel.isLoading {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(viewModel.isLoading ? "Building your plan…" : "Build my plan")
                    }
                }
                .buttonStyle(PPPrimaryButtonStyle())
                .disabled(viewModel.isLoading || trimmed.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("AI setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editorFocused = false }
                }
            }
            .onAppear { viewModel.errorMessage = nil }
            .onDisappear { speech.stopRecording() }
            .sheet(isPresented: $showPlanReview) {
                if let plan = viewModel.lastOnboardingPlan, let wallet = viewModel.wallet {
                    planReviewSheet(plan: plan, wallet: wallet)
                }
            }
        }
    }

    private func planReviewSheet(plan: OnboardingPlan, wallet: WalletState) -> some View {
        NavigationStack {
            List {
                Section("How AI split your ₹\(plan.monthlyAllowancePaisa / 100)") {
                    HStack {
                        Label("Bank Vault (Bills + Emergency Reserve)", systemImage: "lock.fill")
                            .font(.subheadline)
                        Spacer()
                        Text(CurrencyFormatter.formatINR(paisa: wallet.bankVaultPaisa))
                            .font(.subheadline.bold())
                    }
                    if viewModel.lastBankReservePaisa > 0 {
                        Text("Includes \(CurrencyFormatter.formatINR(paisa: viewModel.lastBankReservePaisa)) kept in your bank so your main account isn't drained to ₹0.")
                            .font(.caption)
                            .foregroundStyle(PP.textSecondary)
                    }
                    HStack {
                        Label("Paytm Wallet (Daily Envelopes)", systemImage: "wallet.bifold.fill")
                            .font(.subheadline)
                        Spacer()
                        Text(CurrencyFormatter.formatINR(paisa: wallet.walletBalancePaisa))
                            .font(.subheadline.bold())
                    }
                }

                if let findings = plan.patternFindings, !findings.isEmpty {
                    Section("What Pilot spotted in your 30 days") {
                        ForEach(findings, id: \.self) { line in
                            Label(line, systemImage: "sparkles")
                                .font(.footnote)
                        }
                    }
                }

                Section("Summary") {
                    Text(plan.reasoningSummary)
                        .font(.footnote)
                        .foregroundStyle(PP.textSecondary)
                }
            }
            .navigationTitle("Your AI Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Activate") {
                        showPlanReview = false
                        dismiss()
                        onComplete()
                    }
                }
            }
        }
    }
}

/// What we ask a new user to tell us. Shared by the welcome screen and the setup sheet.
struct SetupTopic: Identifiable {
    let id: String
    let icon: String
    let short: String
    let title: String
    let detail: String
    let tint: Color

    static let all: [SetupTopic] = [
        SetupTopic(id: "income", icon: "indianrupeesign.circle.fill", short: "Monthly money",
                   title: "Money you get each month",
                   detail: "Pocket money from home, stipend or salary, and the date it usually arrives.",
                   tint: PP.success),
        SetupTopic(id: "bills", icon: "house.fill", short: "Fixed bills",
                   title: "Fixed bills",
                   detail: "Rent or PG, mess, Wi-Fi, phone recharge, EMIs. These stay locked in your bank.",
                   tint: PP.navy),
        SetupTopic(id: "spends", icon: "cart.fill", short: "Daily spends",
                   title: "Everyday spending",
                   detail: "Food and Swiggy, metro or auto, groceries, outings. Rough amounts are fine.",
                   tint: EnvelopeName.food.tint),
        SetupTopic(id: "goals", icon: "target", short: "Goals & deadline",
                   title: "What you're saving for",
                   detail: "A trip, a phone, sneakers, an emergency fund. Say how much and by when.",
                   tint: EnvelopeName.goalPocket.tint),
        SetupTopic(id: "habits", icon: "moon.stars.fill", short: "Weak spots",
                   title: "Where money slips away",
                   detail: "Late-night orders, impulse shopping, weekend plans. We'll watch those for you.",
                   tint: PP.warning),
    ]
}
