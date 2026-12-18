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

    var artAssetName: String {
        switch self {
        case .food: return "FoodArt"
        case .commute: return "CommuteArt"
        case .essentials: return "EssentialsArt"
        case .lifestyle: return "LifestyleArt"
        case .buffer: return "BufferArt"
        case .goalPocket: return "GoalVaultArt"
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

struct GoalItem: Codable, Identifiable, Hashable {
    let goalId: String
    let name: String
    let targetAmountPaisa: Int
    let savedPaisa: Int
    let targetDate: String
    let dailySavingNeededPaisa: Int
    let createdAt: String

    var id: String { goalId }

    var progress: Double {
        guard targetAmountPaisa > 0 else { return 0 }
        return min(1.0, max(0.0, Double(savedPaisa) / Double(targetAmountPaisa)))
    }

    enum CodingKeys: String, CodingKey {
        case goalId = "goal_id"
        case name
        case targetAmountPaisa = "target_amount_paisa"
        case savedPaisa = "saved_paisa"
        case targetDate = "target_date"
        case dailySavingNeededPaisa = "daily_saving_needed_paisa"
        case createdAt = "created_at"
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
    let goals: [GoalItem]?
    let monthEndDate: String?
    let autopayCapPaisa: Int
    let mandatePaused: Bool
    let aaConsentGranted: Bool?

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
        case goals
        case monthEndDate = "month_end_date"
        case autopayCapPaisa = "autopay_cap_paisa"
        case mandatePaused = "mandate_paused"
        case aaConsentGranted = "aa_consent_granted"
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
    let patternFindings: [String]?
    let reasoningSummary: String

    enum CodingKeys: String, CodingKey {
        case monthlyAllowancePaisa = "monthly_allowance_paisa"
        case fixedBills = "fixed_bills"
        case goalName = "goal_name"
        case goalAmountPaisa = "goal_amount_paisa"
        case goalDeadlineDays = "goal_deadline_days"
        case spendingWeakness = "spending_weakness"
        case patternFindings = "pattern_findings"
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

struct CategorizedHighlight: Codable, Identifiable {
    let txnId: String
    let merchantName: String
    let amountPaisa: Int
    let envelope: EnvelopeName
    let reason: String

    var id: String { txnId }

    enum CodingKeys: String, CodingKey {
        case txnId = "txn_id"
        case merchantName = "merchant_name"
        case amountPaisa = "amount_paisa"
        case envelope
        case reason
    }
}

struct SpendPulseResponse: Codable {
    let headline: String
    let insight: String
    let suggestedActionTitle: String?
    let shiftFrom: EnvelopeName?
    let shiftTo: EnvelopeName?
    let shiftAmountPaisa: Int?
    let goalId: String?
    let highlights: [CategorizedHighlight]

    enum CodingKeys: String, CodingKey {
        case headline
        case insight
        case suggestedActionTitle = "suggested_action_title"
        case shiftFrom = "shift_from"
        case shiftTo = "shift_to"
        case shiftAmountPaisa = "shift_amount_paisa"
        case goalId = "goal_id"
        case highlights
    }
}

enum PilotIntent: String, Codable {
    case generalAdvice = "GENERAL_ADVICE"
    case rebalanceShift = "REBALANCE_SHIFT"
    case impulseCheck = "IMPULSE_CHECK"
    case createGoal = "CREATE_GOAL"
    case transactionAudit = "TRANSACTION_AUDIT"
}

struct ProposedShift: Codable {
    let fromEnvelope: EnvelopeName
    let toEnvelope: EnvelopeName
    let amountPaisa: Int
    let reason: String

    enum CodingKeys: String, CodingKey {
        case fromEnvelope = "from_envelope"
        case toEnvelope = "to_envelope"
        case amountPaisa = "amount_paisa"
        case reason
    }
}

struct ProposedPurchase: Codable {
    let purchaseDesc: String
    let amountPaisa: Int
    let envelope: EnvelopeName

    enum CodingKeys: String, CodingKey {
        case purchaseDesc = "purchase_desc"
        case amountPaisa = "amount_paisa"
        case envelope
    }
}

struct ProposedGoal: Codable {
    let name: String
    let targetAmountPaisa: Int
    let targetDays: Int

    enum CodingKeys: String, CodingKey {
        case name
        case targetAmountPaisa = "target_amount_paisa"
        case targetDays = "target_days"
    }
}

struct PilotChatRequest: Codable {
    let message: String
    let history: [String]
}

struct DPDPConsentRequest: Codable {
    let granted: Bool
}

struct CoolOffRequest: Codable {
    let purchaseDesc: String
    let amountPaisa: Int

    enum CodingKeys: String, CodingKey {
        case purchaseDesc = "purchase_desc"
        case amountPaisa = "amount_paisa"
    }
}

struct FundGoalRequest: Codable {
    let amountPaisa: Int
    let sourceEnvelope: EnvelopeName?

    enum CodingKeys: String, CodingKey {
        case amountPaisa = "amount_paisa"
        case sourceEnvelope = "source_envelope"
    }
}

struct AudioTranscribeRequest: Codable {
    let audioBase64: String
    let mimeType: String

    enum CodingKeys: String, CodingKey {
        case audioBase64 = "audio_base64"
        case mimeType = "mime_type"
    }
}

struct AudioTranscribeResponse: Codable {
    let transcript: String
}

struct PilotChatAPIResponse: Codable {
    let reply: String
    let intent: PilotIntent
    let proposedShift: ProposedShift?
    let proposedPurchase: ProposedPurchase?
    let purchaseCheck: SpendResult?
    let safeToSpend: SafeToSpendSummary?
    let proposedGoal: ProposedGoal?
    let proposedGoalTargetDate: String?
    let proposedGoalDailyPaisa: Int?
    let highlights: [CategorizedHighlight]

    enum CodingKeys: String, CodingKey {
        case reply
        case intent
        case proposedShift = "proposed_shift"
        case proposedPurchase = "proposed_purchase"
        case purchaseCheck = "purchase_check"
        case safeToSpend = "safe_to_spend"
        case proposedGoal = "proposed_goal"
        case proposedGoalTargetDate = "proposed_goal_target_date"
        case proposedGoalDailyPaisa = "proposed_goal_daily_paisa"
        case highlights
    }
}

struct PilotChatMessage: Identifiable {
    let id = UUID()
    let isUser: Bool
    let text: String
    var response: PilotChatAPIResponse? = nil
    var actionApplied: Bool = false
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
    let analyzeHistory: Bool

    enum CodingKeys: String, CodingKey {
        case rawText = "raw_text"
        case kycLevel = "kyc_level"
        case analyzeHistory = "analyze_history"
    }
}

struct AddGoalRequest: Codable {
    let name: String
    let targetAmountPaisa: Int
    let targetDate: String
    let initialDepositPaisa: Int

    enum CodingKeys: String, CodingKey {
        case name
        case targetAmountPaisa = "target_amount_paisa"
        case targetDate = "target_date"
        case initialDepositPaisa = "initial_deposit_paisa"
    }
}

struct GoalResponse: Codable {
    let goal: GoalItem
    let wallet: WalletState
    let safeToSpend: SafeToSpendSummary

    enum CodingKeys: String, CodingKey {
        case goal
        case wallet
        case safeToSpend = "safe_to_spend"
    }
}

struct ShiftRequest: Codable {
    let fromEnvelope: EnvelopeName
    let toEnvelope: EnvelopeName
    let amountPaisa: Int
    let reason: String

    enum CodingKeys: String, CodingKey {
        case fromEnvelope = "from_envelope"
        case toEnvelope = "to_envelope"
        case amountPaisa = "amount_paisa"
        case reason
    }
}

struct OnboardResponse: Codable {
    let plan: OnboardingPlan
    let wallet: WalletState
    let safeToSpend: SafeToSpendSummary
    let bankReservePaisa: Int?

    enum CodingKeys: String, CodingKey {
        case plan
        case wallet
        case safeToSpend = "safe_to_spend"
        case bankReservePaisa = "bank_reserve_paisa"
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
    let goalDelayDays: Int?
    let delayedGoalName: String?

    enum CodingKeys: String, CodingKey {
        case spendResult = "spend_result"
        case safeToSpend = "safe_to_spend"
        case realityCheck = "reality_check"
        case wallet
        case goalDelayDays = "goal_delay_days"
        case delayedGoalName = "delayed_goal_name"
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
