import Foundation
import Observation

@MainActor
@Observable
final class PocketPilotViewModel {
    var wallet: WalletState?
    var safeToSpend: SafeToSpendSummary?
    var transactions: [Transaction] = []
    var lastOnboardingPlan: OnboardingPlan?
    var lastRealityCheck: SimulatePurchaseResponse?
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

    func submitOnboarding(rawText: String, kycLevel: KYCLevel) async -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let res = try await apiClient.onboard(rawText: rawText, kycLevel: kycLevel)
            lastOnboardingPlan = res.plan
            wallet = res.wallet
            safeToSpend = res.safeToSpend
            statusBanner = "Envelopes updated from Hinglish onboarding plan."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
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
