import SwiftUI

struct PilotChatView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var inputText: String = ""
    @State private var speech = SpeechRecognizer()
    @FocusState private var isFocused: Bool

    private let starterPrompts: [String] = [
        "Audit my 30-day spends",
        "2400 ke sneakers le lu kya?",
        "PS5 lena hai 50k ka 60 din mein",
        "Fix my Food budget",
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            briefingCard

                            ForEach(viewModel.chatMessages) { msg in
                                messageBubble(msg)
                                    .id(msg.id)
                            }

                            if viewModel.isSendingChat {
                                HStack(spacing: 10) {
                                    Image("PilotMascot")
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 28, height: 28)
                                        .clipShape(Circle())
                                    ProgressView()
                                    Text("Pilot is thinking…")
                                        .font(.caption)
                                        .foregroundStyle(PP.textSecondary)
                                }
                                .padding(12)
                                .background(PP.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .id("typing")
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: viewModel.chatMessages.count) { _, _ in
                        if let last = viewModel.chatMessages.last {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }

                starterChipsBar

                if speech.isRecording {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .foregroundStyle(PP.danger)
                            .symbolEffect(.variableColor.iterative, isActive: speech.isRecording)
                        Text("Listening… tap Stop when done")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(PP.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                } else if speech.isTranscribing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Transcribing Hinglish with Gemini…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(PP.accent)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                composerBar
            }
            .background(PP.background.ignoresSafeArea())
            .navigationTitle("Pilot AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Image("PilotMascot")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 30, height: 30)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let safe = viewModel.safeToSpend {
                        Text("\(CurrencyFormatter.formatINR(paisa: safe.dailySafeToSpendPaisa))/day")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PP.accent)
                    }
                }
            }
            .task {
                if viewModel.spendPulse == nil && !viewModel.isLoadingPulse {
                    await viewModel.loadSpendPulse()
                }
            }
        }
    }

    // MARK: - Proactive Briefing

    @ViewBuilder
    private var briefingCard: some View {
        if viewModel.wallet?.aaConsentGranted == false {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.shield.fill")
                    .foregroundStyle(PP.warning)
                Text("30-day UPI history is paused under DPDP consent — Pilot can still answer wallet math questions.")
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 12)
        }

        if let pulse = viewModel.spendPulse {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(PP.accent)
                    Text("Live 30-Day Briefing")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PP.accent)
                }

                Text(pulse.headline)
                    .font(.subheadline.bold())
                    .foregroundStyle(PP.ink)

                Text(pulse.insight)
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let actionTitle = pulse.suggestedActionTitle,
                   pulse.shiftFrom != nil,
                   pulse.shiftTo != nil,
                   (pulse.shiftAmountPaisa ?? 0) > 0 {
                    Button {
                        Task { await viewModel.applyPulseShift() }
                    } label: {
                        Label(actionTitle, systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(PP.blueSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(PP.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isLoading)
                }
            }
            .ppCard()
        } else if viewModel.isLoadingPulse {
            HStack(spacing: 10) {
                ProgressView()
                Text("Pilot is reading your 30-day transaction patterns…")
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 14)
        }
    }

    // MARK: - Chat Bubbles + Inline Action Cards

    @ViewBuilder
    private func messageBubble(_ msg: PilotChatMessage) -> some View {
        if msg.isUser {
            HStack {
                Spacer(minLength: 48)
                Text(msg.text)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(PP.accent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image("PilotMascot")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 28, height: 28)
                        .clipShape(Circle())

                    Text(msg.text)
                        .font(.subheadline)
                        .foregroundStyle(PP.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PP.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(PP.hairline, lineWidth: 1)
                        )
                }

                if let res = msg.response {
                    inlineActionCards(msg: msg, res: res)
                        .padding(.leading, 36)
                }
            }
        }
    }

    @ViewBuilder
    private func inlineActionCards(msg: PilotChatMessage, res: PilotChatAPIResponse) -> some View {
        if let shift = res.proposedShift {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    "Recommended Fix: Move \(CurrencyFormatter.formatINR(paisa: shift.amountPaisa)) to \(shift.toEnvelope.displayName)",
                    systemImage: "wand.and.stars"
                )
                .font(.caption.bold())
                .foregroundStyle(PP.ink)

                Text(shift.reason)
                    .font(.caption2)
                    .foregroundStyle(PP.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Takes from \(shift.fromEnvelope.displayName) · Reversible anytime in Log")
                    .font(.caption2)
                    .foregroundStyle(PP.textSecondary.opacity(0.8))

                if msg.actionApplied {
                    Label("Approved & applied to wallet", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PP.success)
                } else {
                    Button("Approve & Apply") {
                        Task { await viewModel.applyProposedShift(messageId: msg.id, shift: shift) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(PP.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 12)
        }

        if let purchase = res.proposedPurchase, let check = res.purchaseCheck {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(
                        check.requiresRealityCheck ? "Reality Check" : "Fits Your Budget",
                        systemImage: check.requiresRealityCheck ? "exclamationmark.triangle.fill" : "checkmark.shield.fill"
                    )
                    .font(.caption.bold())
                    .foregroundStyle(check.requiresRealityCheck ? PP.warning : PP.success)
                    Spacer()
                    Text(CurrencyFormatter.formatINR(paisa: purchase.amountPaisa))
                        .font(.caption.bold())
                }

                if check.shortfallPaisa > 0 {
                    Text("Shortfall: \(CurrencyFormatter.formatINR(paisa: check.shortfallPaisa)) beyond \(purchase.envelope.displayName) + Buffer")
                        .font(.caption2)
                        .foregroundStyle(PP.textSecondary)
                }

                if msg.actionApplied {
                    Label("Recorded in wallet", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PP.success)
                } else if !check.requiresRealityCheck {
                    Button("Record Spend") {
                        Task {
                            await viewModel.commitProposedPurchase(
                                messageId: msg.id, purchase: purchase, overrideGoal: false
                            )
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(PP.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 12)
        }

        if let goal = res.proposedGoal {
            VStack(alignment: .leading, spacing: 8) {
                Label("Goal: \(goal.name)", systemImage: "target")
                    .font(.caption.bold())
                    .foregroundStyle(PP.success)

                HStack {
                    Text("Target: \(CurrencyFormatter.formatINR(paisa: goal.targetAmountPaisa))")
                    Spacer()
                    if let daily = res.proposedGoalDailyPaisa {
                        Text("Save \(CurrencyFormatter.formatINR(paisa: daily))/day")
                            .bold()
                    }
                }
                .font(.caption2)
                .foregroundStyle(PP.textSecondary)

                if msg.actionApplied {
                    Label("Goal added to Home", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PP.success)
                } else {
                    Button("Add to Goal Pocket") {
                        Task {
                            await viewModel.applyProposedGoal(
                                messageId: msg.id,
                                goal: goal,
                                targetDateString: res.proposedGoalTargetDate
                            )
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(PP.success)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 12)
        }

        if !res.highlights.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(res.highlights) { item in
                    HStack(alignment: .top, spacing: 8) {
                        PPChip(text: item.envelope.displayName, tint: item.envelope.tint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(item.merchantName) · \(CurrencyFormatter.formatINR(paisa: item.amountPaisa))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(PP.ink)
                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(PP.textSecondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ppCard(padding: 12)
        }
    }

    // MARK: - Starter Chips & Composer

    private var starterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(starterPrompts, id: \.self) { prompt in
                    Button {
                        Task { await viewModel.sendChatMessage(prompt) }
                    } label: {
                        Text(prompt)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(PP.card, in: Capsule())
                            .overlay(Capsule().stroke(PP.hairline, lineWidth: 1))
                            .foregroundStyle(PP.ink)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSendingChat)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var composerBar: some View {
        HStack(spacing: 10) {
            Button {
                speech.toggleRecording(baseURL: viewModel.baseURL) { spoken in
                    inputText = spoken
                }
            } label: {
                if speech.isTranscribing {
                    ProgressView()
                        .frame(width: 30, height: 30)
                } else {
                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(speech.isRecording ? PP.danger : PP.accent)
                }
            }
            .disabled(speech.isTranscribing)
            .accessibilityLabel(speech.isRecording ? "Stop recording" : "Speak to Pilot")

            TextField("Ask or speak in English / Hinglish…", text: $inputText)
                .focused($isFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(PP.card, in: Capsule())
                .overlay(Capsule().stroke(PP.hairline, lineWidth: 1))
                .submitLabel(.send)
                .onSubmit { submit() }

            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(
                        inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSendingChat
                        ? PP.textSecondary.opacity(0.4)
                        : PP.accent
                    )
            }
            .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSendingChat)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private func submit() {
        speech.stopRecording()
        let text = inputText
        inputText = ""
        isFocused = false
        Task { await viewModel.sendChatMessage(text) }
    }
}
