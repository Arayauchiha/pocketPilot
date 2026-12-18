import Foundation
import Observation

@MainActor
@Observable
final class PocketPilotViewModel {
    var wallet: WalletState?
    var safeToSpend: SafeToSpendSummary?
    var transactions: [Transaction] = []
    var lastOnboardingPlan: OnboardingPlan?
    var lastBankReservePaisa: Int = 0
    var lastRealityCheck: SimulatePurchaseResponse?
    var spendPulse: SpendPulseResponse?
    var isLoadingPulse: Bool = false
    var chatMessages: [PilotChatMessage] = []
    var isSendingChat: Bool = false
    var categorizations: [String: CategorizationResult] = [:]
    var isLoading: Bool = false
    var errorMessage: String?
    var statusBanner: String?
    var selectedTab: AppTab = .home
    /// True once the first /state call has finished (successfully or not).
    var hasLoadedOnce: Bool = false

    /// A user is set up once the engine has run an onboarding allocation.
    var isOnboarded: Bool {
        wallet?.actionLog.contains { $0.actionType == "ONBOARDING_ALLOCATION" } ?? false
    }

    var baseURL: String {
        didSet {
            apiClient.baseURLString = baseURL
        }
    }

    private let apiClient: PocketPilotAPIClient

    init(baseURL: String = "http://localhost:8000") {
        self.baseURL = baseURL
        self.apiClient = PocketPilotAPIClient(baseURLString: baseURL)
    }

    func loadInitialData() async {
        await refreshState()
        await loadTransactions(limit: 30)
        await loadSpendPulse()
    }

    func refreshState() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let state = try await apiClient.fetchState()
            wallet = state.wallet
            safeToSpend = state.safeToSpend
        } catch {
            errorMessage = error.localizedDescription
        }
        hasLoadedOnce = true
    }

    func submitOnboarding(rawText: String, kycLevel: KYCLevel, analyzeHistory: Bool = true) async -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.onboard(
                rawText: rawText,
                kycLevel: kycLevel,
                analyzeHistory: analyzeHistory
            )
            lastOnboardingPlan = res.plan
            lastBankReservePaisa = res.bankReservePaisa ?? 0
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Envelopes updated from AI analysis."
            await loadSpendPulse()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func loadSpendPulse() async {
        guard isOnboarded else { return }
        isLoadingPulse = true
        defer { isLoadingPulse = false }
        do {
            spendPulse = try await apiClient.fetchSpendPulse()
        } catch {
            // Non-blocking insight; don't overwrite primary error banner unless empty
        }
    }

    func applyPulseShift() async {
        guard let pulse = spendPulse,
              let from = pulse.shiftFrom,
              let to = pulse.shiftTo,
              let amount = pulse.shiftAmountPaisa,
              amount > 0 else { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            if to == .goalPocket, let goalId = pulse.goalId {
                let res = try await apiClient.fundGoal(
                    goalId: goalId,
                    amountPaisa: amount,
                    sourceEnvelope: from
                )
                wallet = res.wallet
                safeToSpend = res.safeToSpend
                statusBanner = "Funded '\(res.goal.name)' with \(CurrencyFormatter.formatINR(paisa: amount))."
            } else {
                let res = try await apiClient.shiftEnvelopes(
                    from: from,
                    to: to,
                    amountPaisa: amount,
                    reason: pulse.suggestedActionTitle ?? "AI Spend Pulse rebalance"
                )
                wallet = res.wallet
                safeToSpend = res.safeToSpend
                statusBanner = pulse.suggestedActionTitle ?? "Rebalanced envelopes."
            }
            await loadSpendPulse()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func fundGoal(goalId: String, amountPaisa: Int, sourceEnvelope: EnvelopeName?) async -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.fundGoal(
                goalId: goalId,
                amountPaisa: amountPaisa,
                sourceEnvelope: sourceEnvelope
            )
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Added \(CurrencyFormatter.formatINR(paisa: amountPaisa)) to '\(res.goal.name)'."
            await loadSpendPulse()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func addGoal(name: String, targetAmountPaisa: Int, targetDate: Date, initialDepositPaisa: Int = 0) async -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .iso8601)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        let dateStr = fmt.string(from: targetDate)

        do {
            let res = try await apiClient.addGoal(
                name: name,
                targetAmountPaisa: targetAmountPaisa,
                targetDate: dateStr,
                initialDepositPaisa: initialDepositPaisa
            )
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Goal '\(res.goal.name)' added."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func sendChatMessage(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        chatMessages.append(PilotChatMessage(isUser: true, text: trimmed))
        isSendingChat = true
        errorMessage = nil
        defer { isSendingChat = false }

        let history = chatMessages.dropLast().suffix(6).map { msg in
            "\(msg.isUser ? "User" : "Pilot"): \(msg.text)"
        }

        do {
            let res = try await apiClient.chatWithPilot(message: trimmed, history: history)
            chatMessages.append(PilotChatMessage(isUser: false, text: res.reply, response: res))
        } catch {
            chatMessages.append(
                PilotChatMessage(isUser: false, text: "I couldn't reach Gemini right now: \(error.localizedDescription)")
            )
        }
    }

    func applyProposedShift(messageId: UUID, shift: ProposedShift) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.shiftEnvelopes(
                from: shift.fromEnvelope,
                to: shift.toEnvelope,
                amountPaisa: shift.amountPaisa,
                reason: shift.reason
            )
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            if let idx = chatMessages.firstIndex(where: { $0.id == messageId }) {
                chatMessages[idx].actionApplied = true
            }
            statusBanner = "Shifted \(CurrencyFormatter.formatINR(paisa: shift.amountPaisa)) from \(shift.fromEnvelope.displayName) → \(shift.toEnvelope.displayName)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyProposedGoal(messageId: UUID, goal: ProposedGoal, targetDateString: String?) async {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .iso8601)
        fmt.locale = Locale(identifier: .init("en_US_POSIX"))
        fmt.dateFormat = "yyyy-MM-dd"
        let parsedDate = targetDateString.flatMap { fmt.date(from: $0) }
            ?? Calendar.current.date(byAdding: .day, value: max(1, goal.targetDays), to: Date())
            ?? Date()

        let ok = await addGoal(name: goal.name, targetAmountPaisa: goal.targetAmountPaisa, targetDate: parsedDate)
        if ok, let idx = chatMessages.firstIndex(where: { $0.id == messageId }) {
            chatMessages[idx].actionApplied = true
        }
    }

    func commitProposedPurchase(messageId: UUID, purchase: ProposedPurchase, overrideGoal: Bool) async {
        let days = safeToSpend?.daysRemaining ?? 13
        let res = await simulatePurchase(
            purchaseDesc: purchase.purchaseDesc,
            amountPaisa: purchase.amountPaisa,
            envelope: purchase.envelope,
            remainingDays: days,
            commit: true,
            allowRealityCheckOverride: overrideGoal
        )
        if res != nil, let idx = chatMessages.firstIndex(where: { $0.id == messageId }) {
            chatMessages[idx].actionApplied = true
        }
    }

    func loadTransactions(limit: Int? = 30) async {
        do {
            let res = try await apiClient.fetchTransactions(limit: limit)
            transactions = res.transactions
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func categorize(txnId: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.categorizeTransaction(txnId: txnId)
            categorizations[txnId] = res
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func simulatePurchase(
        purchaseDesc: String,
        amountPaisa: Int,
        envelope: EnvelopeName,
        remainingDays: Int,
        commit: Bool = false,
        allowRealityCheckOverride: Bool = false
    ) async -> SimulatePurchaseResponse? {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.simulatePurchase(
                purchaseDesc: purchaseDesc,
                amountPaisa: amountPaisa,
                envelope: envelope,
                remainingDays: remainingDays,
                commit: commit,
                allowRealityCheckOverride: allowRealityCheckOverride
            )
            lastRealityCheck = res
            wallet = res.wallet
            if commit {
                safeToSpend = res.safeToSpend
                statusBanner = "Purchase recorded: \(purchaseDesc)."
            }
            return res
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func revertAction(actionId: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.revertAction(actionId: actionId)
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Reverted action \(actionId)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func runAutoSweep() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.runAutoSweep()
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Pilot swept spare cash into your Goal Pocket."
            await loadSpendPulse()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setTrustMode(_ mode: TrustMode) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.updateTrustMode(mode)
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Trust Dial set to \(mode.rawValue)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setAAConsent(_ granted: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.setAAConsent(granted: granted)
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            if granted {
                await loadSpendPulse()
            } else {
                spendPulse = nil
            }
            statusBanner = granted
                ? "DPDP AA data consent granted."
                : "DPDP AA data consent revoked — AI feed access paused."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func parkCoolOff(purchaseDesc: String, amountPaisa: Int) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.parkCoolOff(purchaseDesc: purchaseDesc, amountPaisa: amountPaisa)
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "48h cool-off parked for \(purchaseDesc)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scheduleEMandate(amountPaisa: Int, targetEnvelope: EnvelopeName, pinVerified: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.scheduleEMandate(
                amountPaisa: amountPaisa,
                targetEnvelope: targetEnvelope,
                oneTimePinVerified: pinVerified
            )
            wallet = res.wallet
            statusBanner = "Scheduled \(res.mandate.mandateId) (24h RBI pre-debit notice active)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func executeEMandate(mandateId: String, simulateHoursElapsed: Int) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.executeEMandate(
                mandateId: mandateId,
                simulateHoursElapsed: simulateHoursElapsed
            )
            wallet = res.wallet
            await refreshState()
            statusBanner = "Executed \(mandateId): Wallet funded."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func skipEMandate(mandateId: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.skipEMandate(mandateId: mandateId)
            wallet = res.wallet
            statusBanner = "Skipped this reload. No money will leave your bank."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateMandateSettings(capPaisa: Int? = nil, paused: Bool? = nil) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.updateMandateSettings(capPaisa: capPaisa, paused: paused)
            wallet = res.wallet
            safeToSpend = res.safeToSpend
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - TEMP(new-user-testing)

    func loadDemo() async {
        await applyDevState { try await self.apiClient.devLoadDemo() }
        await loadTransactions(limit: 30)
        await loadSpendPulse()
    }

    func resetToNewUser() async {
        await applyDevState { try await self.apiClient.devResetNewUser() }
        selectedTab = .home
    }

    private func applyDevState(_ call: () async throws -> StateResponse) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let res = try await call()
            wallet = res.wallet
            safeToSpend = res.safeToSpend
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
