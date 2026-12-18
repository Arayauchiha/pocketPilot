import Foundation

// MARK: - Enums

enum KYCLevel: String, Codable, CaseIterable, Identifiable {
    case minKYC = "MIN_KYC"
    case fullKYC = "FULL_KYC"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .minKYC: return "Min-KYC (₹10,000 cap)"
        case .fullKYC: return "Full-KYC (₹2,00,000 cap)"
        }
    }

    var capPaisa: Int {
        switch self {
        case .minKYC: return 1_000_000
        case .fullKYC: return 20_000_000
        }
    }
}

enum TrustMode: String, Codable, CaseIterable, Identifiable {
    case advise = "ADVISE"
    case copilot = "COPILOT"
    case autopilot = "AUTOPILOT"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .advise: return "Nudges only — you approve every move"
        case .copilot: return "Auto-spillover & smart categorisation with 1-tap revert"
        case .autopilot: return "Full autonomous envelope balancing within RBI caps"
        }
    }
}

enum EnvelopeName: String, Codable, CaseIterable, Identifiable {
    case food = "FOOD"
    case commute = "COMMUTE"
    case essentials = "ESSENTIALS"
    case lifestyle = "LIFESTYLE"
    case buffer = "BUFFER"
    case goalPocket = "GOAL_POCKET"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .food: return "Food"
        case .commute: return "Commute"
        case .essentials: return "Essentials"
        case .lifestyle: return "Lifestyle"
        case .buffer: return "Buffer"
        case .goalPocket: return "Goal Pocket"
        }
    }

    var symbolName: String {
        switch self {
        case .food: return "fork.knife"
        case .commute: return "tram.fill"
        case .essentials: return "bolt.fill"
        case .lifestyle: return "sparkles"
        case .buffer: return "shield.lefthalf.filled"
        case .goalPocket: return "lock.fill"
        }
    }
}

enum SpendStatus: String, Codable {
    case completed = "COMPLETED"
    case completedWithSpillover = "COMPLETED_WITH_SPILLOVER"
    case requiresRealityCheck = "REQUIRES_REALITY_CHECK"
    case rejected = "REJECTED"
}

enum EMandateStatus: String, Codable {
    case pendingNotice = "PENDING_NOTICE"
    case executable = "EXECUTABLE"
    case completed = "COMPLETED"
    case cancelled = "CANCELLED"
}

// MARK: - Formatting Helpers

enum CurrencyFormatter {
    private static let inrFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_IN")
        f.maximumFractionDigits = 0
        return f
    }()

    static func formatINR(paisa: Int) -> String {
        let sign = paisa < 0 ? "-" : ""
        let rupees = abs(paisa) / 100
        let formatted = inrFormatter.string(from: NSNumber(value: rupees)) ?? "\(rupees)"
        return "\(sign)₹\(formatted)"
    }

    static func formatINRPrecise(paisa: Int) -> String {
        let sign = paisa < 0 ? "-" : ""
        let absPaisa = abs(paisa)
        let rupees = absPaisa / 100
        let rem = absPaisa % 100
        let formatted = inrFormatter.string(from: NSNumber(value: rupees)) ?? "\(rupees)"
        if rem == 0 {
            return "\(sign)₹\(formatted)"
        }
        return String(format: "%@₹%@.%02d", sign, formatted, rem)
    }
}

// MARK: - Core Wallet & State Models

struct Envelope: Codable, Identifiable {
    let name: EnvelopeName
    let balancePaisa: Int
    let allocatedPaisa: Int

    var id: String { name.rawValue }

    var progress: Double {
        guard allocatedPaisa > 0 else { return balancePaisa > 0 ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(balancePaisa) / Double(allocatedPaisa)))
    }

    enum CodingKeys: String, CodingKey {
        case name
        case balancePaisa = "balance_paisa"
        case allocatedPaisa = "allocated_paisa"
    }
}

struct EMandateTopUp: Codable, Identifiable {
    let mandateId: String
    let amountPaisa: Int
    let targetEnvelope: EnvelopeName
    let status: EMandateStatus
    let noticeSentAt: String
    let scheduledDebitAt: String
    let oneTimePinVerified: Bool
    let executedAt: String?

    var id: String { mandateId }

    enum CodingKeys: String, CodingKey {
        case mandateId = "mandate_id"
        case amountPaisa = "amount_paisa"
        case targetEnvelope = "target_envelope"
        case status
        case noticeSentAt = "notice_sent_at"
        case scheduledDebitAt = "scheduled_debit_at"
        case oneTimePinVerified = "one_time_pin_verified"
        case executedAt = "executed_at"
    }
}

struct ActionLogEntry: Codable, Identifiable {
    let actionId: String
    let timestamp: String
    let actionType: String
    let trustMode: TrustMode
    let description: String
    let deltasPaisa: [String: Int]
    let reversible: Bool
    let reverted: Bool
    let revertedAt: String?

    var id: String { actionId }

    enum CodingKeys: String, CodingKey {
        case actionId = "action_id"
        case timestamp
        case actionType = "action_type"
        case trustMode = "trust_mode"
        case description
        case deltasPaisa = "deltas_paisa"
        case reversible
        case reverted
        case revertedAt = "reverted_at"
    }
}

struct WalletState: Codable {
    let userId: String
    let kycLevel: KYCLevel
    let trustMode: TrustMode
    let bankVaultPaisa: Int
    let bankVaultOverflowPaisa: Int
    let walletBalancePaisa: Int
    let envelopes: [String: Envelope]
    let pendingTopups: [EMandateTopUp]
    let actionLog: [ActionLogEntry]
    let monthEndDate: String?
    let autopayCapPaisa: Int
    let mandatePaused: Bool

    func envelope(_ name: EnvelopeName) -> Envelope {
        envelopes[name.rawValue] ?? Envelope(name: name, balancePaisa: 0, allocatedPaisa: 0)
    }

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case kycLevel = "kyc_level"
        case trustMode = "trust_mode"
        case bankVaultPaisa = "bank_vault_paisa"
        case bankVaultOverflowPaisa = "bank_vault_overflow_paisa"
        case walletBalancePaisa = "wallet_balance_paisa"
        case envelopes
        case pendingTopups = "pending_topups"
        case actionLog = "action_log"
        case monthEndDate = "month_end_date"
        case autopayCapPaisa = "autopay_cap_paisa"
        case mandatePaused = "mandate_paused"
    }
}

struct SafeToSpendSummary: Codable {
    let daysRemaining: Int
    let totalSpendablePaisa: Int
    let dailySafeToSpendPaisa: Int
    let perEnvelopeDailyPaisa: [String: Int]

    enum CodingKeys: String, CodingKey {
        case daysRemaining = "days_remaining"
        case totalSpendablePaisa = "total_spendable_paisa"
        case dailySafeToSpendPaisa = "daily_safe_to_spend_paisa"
        case perEnvelopeDailyPaisa = "per_envelope_daily_paisa"
    }
}

struct SpendResult: Codable {
    let status: SpendStatus
    let amountPaisa: Int
    let targetEnvelope: EnvelopeName
    let debitedBreakdownPaisa: [String: Int]
    let requiresRealityCheck: Bool
    let shortfallPaisa: Int
    let reason: String
    let actionIds: [String]

    enum CodingKeys: String, CodingKey {
        case status
        case amountPaisa = "amount_paisa"
        case targetEnvelope = "target_envelope"
        case debitedBreakdownPaisa = "debited_breakdown_paisa"
        case requiresRealityCheck = "requires_reality_check"
        case shortfallPaisa = "shortfall_paisa"
        case reason
        case actionIds = "action_ids"
    }
}

// MARK: - AI Copilot & Transactions Models

struct FixedBill: Codable, Identifiable {
    let name: String
    let amountPaisa: Int

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case amountPaisa = "amount_paisa"
    }
}

struct OnboardingPlan: Codable {
    let monthlyAllowancePaisa: Int
    let fixedBills: [FixedBill]
    let goalName: String?
    let goalAmountPaisa: Int
    let goalDeadlineDays: Int?
    let spendingWeakness: String?
    let reasoningSummary: String

    enum CodingKeys: String, CodingKey {
        case monthlyAllowancePaisa = "monthly_allowance_paisa"
        case fixedBills = "fixed_bills"
        case goalName = "goal_name"
        case goalAmountPaisa = "goal_amount_paisa"
        case goalDeadlineDays = "goal_deadline_days"
        case spendingWeakness = "spending_weakness"
        case reasoningSummary = "reasoning_summary"
    }
}

struct Transaction: Codable, Identifiable {
    let txnId: String
    let timestamp: String
    let type: String
    let mode: String
    let rail: String
    let amountPaisa: Int
    let mcc: String
    let merchantName: String
    let vpa: String?
    let narration: String
    let currentBalancePaisa: Int?
    let envelopeHint: EnvelopeName?

    var id: String { txnId }

    enum CodingKeys: String, CodingKey {
        case txnId = "txn_id"
        case timestamp
        case type
        case mode
        case rail
        case amountPaisa = "amount_paisa"
        case mcc
        case merchantName = "merchant_name"
        case vpa
        case narration
        case currentBalancePaisa = "current_balance_paisa"
        case envelopeHint = "envelope_hint"
    }
}

struct CategorizationResult: Codable {
    let envelope: EnvelopeName
    let confidence: Double
    let reason: String
}

struct RealityCheckOption: Codable, Identifiable {
    let title: String
    let actionHint: String
    let amountPaisa: Int?

    var id: String { title }

    enum CodingKeys: String, CodingKey {
        case title
        case actionHint = "action_hint"
        case amountPaisa = "amount_paisa"
    }
}

struct RealityCheckResponse: Codable {
    let message: String
    let options: [RealityCheckOption]
}

// MARK: - API Request & Response Payloads

struct HealthResponse: Codable {
    let status: String
    let service: String
}

struct StateResponse: Codable {
    let wallet: WalletState
    let safeToSpend: SafeToSpendSummary

    enum CodingKeys: String, CodingKey {
        case wallet
        case safeToSpend = "safe_to_spend"
    }
}

struct OnboardRequest: Codable {
    let rawText: String
    let kycLevel: KYCLevel

    enum CodingKeys: String, CodingKey {
        case rawText = "raw_text"
        case kycLevel = "kyc_level"
    }
}

struct OnboardResponse: Codable {
    let plan: OnboardingPlan
    let wallet: WalletState
    let safeToSpend: SafeToSpendSummary

    enum CodingKeys: String, CodingKey {
        case plan
        case wallet
        case safeToSpend = "safe_to_spend"
    }
}

struct TransactionsResponse: Codable {
    let schema: String?
    let accountMasked: String?
    let currency: String?
    let transactions: [Transaction]

    enum CodingKeys: String, CodingKey {
        case schema
        case accountMasked = "account_masked"
        case currency
        case transactions
    }
}

struct CategorizeRequest: Codable {
    let txnId: String
}

struct SimulatePurchaseRequest: Codable {
    let purchaseDesc: String
    let amountPaisa: Int
    let envelope: EnvelopeName
    let remainingDays: Int
    let commit: Bool
    let allowRealityCheckOverride: Bool

    enum CodingKeys: String, CodingKey {
        case purchaseDesc = "purchase_desc"
        case amountPaisa = "amount_paisa"
        case envelope
        case remainingDays = "remaining_days"
        case commit
        case allowRealityCheckOverride = "allow_reality_check_override"
    }
}

struct SimulatePurchaseResponse: Codable {
    let spendResult: SpendResult
    let safeToSpend: SafeToSpendSummary
    let realityCheck: RealityCheckResponse
    let wallet: WalletState

    enum CodingKeys: String, CodingKey {
        case spendResult = "spend_result"
        case safeToSpend = "safe_to_spend"
        case realityCheck = "reality_check"
        case wallet
    }
}

struct RevertResponse: Codable {
    let revertedAction: ActionLogEntry
    let wallet: WalletState
    let safeToSpend: SafeToSpendSummary

    enum CodingKeys: String, CodingKey {
        case revertedAction = "reverted_action"
        case wallet
        case safeToSpend = "safe_to_spend"
    }
}

struct TrustModeRequest: Codable {
    let trustMode: TrustMode

    enum CodingKeys: String, CodingKey {
        case trustMode = "trust_mode"
    }
}

struct ScheduleEMandateRequest: Codable {
    let amountPaisa: Int
    let targetEnvelope: EnvelopeName
    let oneTimePinVerified: Bool

    enum CodingKeys: String, CodingKey {
        case amountPaisa = "amount_paisa"
        case targetEnvelope = "target_envelope"
        case oneTimePinVerified = "one_time_pin_verified"
    }
}

struct ExecuteEMandateRequest: Codable {
    let simulateHoursElapsed: Int

    enum CodingKeys: String, CodingKey {
        case simulateHoursElapsed = "simulate_hours_elapsed"
    }
}

struct MandateSettingsRequest: Codable {
    let autopayCapPaisa: Int?
    let paused: Bool?

    enum CodingKeys: String, CodingKey {
        case autopayCapPaisa = "autopay_cap_paisa"
        case paused
    }
}

struct EMandateResponse: Codable {
    let mandate: EMandateTopUp
    let wallet: WalletState
}

struct APIErrorPayload: Codable {
    let detail: String
}
