import Foundation

enum PocketPilotAPIError: LocalizedError {
    case invalidURL(String)
    case serverError(statusCode: Int, message: String)
    case decodingError(Error)
    case transportError(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid backend URL: \(raw)"
        case .serverError(let code, let message):
            return "Server error (\(code)): \(message)"
        case .decodingError(let err):
            return "Response decoding failed: \(err.localizedDescription)"
        case .transportError(let err):
            return "Network error: \(err.localizedDescription)"
        }
    }
}

final class PocketPilotAPIClient {
    var baseURLString: String
    private let session: URLSession
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(baseURLString: String = "http://localhost:8000", session: URLSession = .shared) {
        self.baseURLString = baseURLString
        self.session = session
    }

    private func makeURL(path: String) throws -> URL {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)\(path)") else {
            throw PocketPilotAPIError.invalidURL("\(trimmed)\(path)")
        }
        return url
    }

    private func perform<T: Decodable>(
        path: String,
        method: String = "GET",
        bodyData: Data? = nil
    ) async throws -> T {
        let url = try makeURL(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw PocketPilotAPIError.transportError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw PocketPilotAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }

        guard (200...299).contains(http.statusCode) else {
            if let errPayload = try? decoder.decode(APIErrorPayload.self, from: data) {
                throw PocketPilotAPIError.serverError(statusCode: http.statusCode, message: errPayload.detail)
            }
            let rawText = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw PocketPilotAPIError.serverError(statusCode: http.statusCode, message: rawText)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw PocketPilotAPIError.decodingError(error)
        }
    }

    // MARK: - Endpoints

    func health() async throws -> HealthResponse {
        try await perform(path: "/health")
    }

    func fetchState() async throws -> StateResponse {
        try await perform(path: "/state")
    }

    func onboard(rawText: String, kycLevel: KYCLevel, analyzeHistory: Bool = true) async throws -> OnboardResponse {
        let body = try encoder.encode(
            OnboardRequest(rawText: rawText, kycLevel: kycLevel, analyzeHistory: analyzeHistory)
        )
        return try await perform(path: "/onboard", method: "POST", bodyData: body)
    }

    func addGoal(
        name: String,
        targetAmountPaisa: Int,
        targetDate: String,
        initialDepositPaisa: Int = 0
    ) async throws -> GoalResponse {
        let body = try encoder.encode(
            AddGoalRequest(
                name: name,
                targetAmountPaisa: targetAmountPaisa,
                targetDate: targetDate,
                initialDepositPaisa: initialDepositPaisa
            )
        )
        return try await perform(path: "/goals", method: "POST", bodyData: body)
    }

    func fetchSpendPulse() async throws -> SpendPulseResponse {
        try await perform(path: "/ai/pulse")
    }

    func shiftEnvelopes(
        from: EnvelopeName,
        to: EnvelopeName,
        amountPaisa: Int,
        reason: String = ""
    ) async throws -> StateResponse {
        let body = try encoder.encode(
            ShiftRequest(fromEnvelope: from, toEnvelope: to, amountPaisa: amountPaisa, reason: reason)
        )
        return try await perform(path: "/shift", method: "POST", bodyData: body)
    }

    func chatWithPilot(message: String, history: [String]) async throws -> PilotChatAPIResponse {
        let body = try encoder.encode(PilotChatRequest(message: message, history: history))
        return try await perform(path: "/ai/chat", method: "POST", bodyData: body)
    }

    func setAAConsent(granted: Bool) async throws -> StateResponse {
        let body = try encoder.encode(DPDPConsentRequest(granted: granted))
        return try await perform(path: "/dpdp-consent", method: "POST", bodyData: body)
    }

    func parkCoolOff(purchaseDesc: String, amountPaisa: Int) async throws -> StateResponse {
        let body = try encoder.encode(CoolOffRequest(purchaseDesc: purchaseDesc, amountPaisa: amountPaisa))
        return try await perform(path: "/cool-off", method: "POST", bodyData: body)
    }

    func fundGoal(goalId: String, amountPaisa: Int, sourceEnvelope: EnvelopeName?) async throws -> GoalResponse {
        let body = try encoder.encode(FundGoalRequest(amountPaisa: amountPaisa, sourceEnvelope: sourceEnvelope))
        return try await perform(path: "/goals/\(goalId)/fund", method: "POST", bodyData: body)
    }

    func runAutoSweep() async throws -> StateResponse {
        try await perform(path: "/ai/auto-sweep", method: "POST")
    }

    func transcribeAudio(base64: String, mimeType: String = "audio/mp4") async throws -> AudioTranscribeResponse {
        let body = try encoder.encode(AudioTranscribeRequest(audioBase64: base64, mimeType: mimeType))
        return try await perform(path: "/ai/transcribe", method: "POST", bodyData: body)
    }

    func fetchTransactions(limit: Int? = nil) async throws -> TransactionsResponse {
        let path = limit.map { "/transactions?limit=\($0)" } ?? "/transactions"
        return try await perform(path: path)
    }

    func categorizeTransaction(txnId: String) async throws -> CategorizationResult {
        let body = try encoder.encode(CategorizeRequest(txnId: txnId))
        return try await perform(path: "/transactions/categorize", method: "POST", bodyData: body)
    }

    func simulatePurchase(
        purchaseDesc: String,
        amountPaisa: Int,
        envelope: EnvelopeName,
        remainingDays: Int,
        commit: Bool = false,
        allowRealityCheckOverride: Bool = false
    ) async throws -> SimulatePurchaseResponse {
        let payload = SimulatePurchaseRequest(
            purchaseDesc: purchaseDesc,
            amountPaisa: amountPaisa,
            envelope: envelope,
            remainingDays: remainingDays,
            commit: commit,
            allowRealityCheckOverride: allowRealityCheckOverride
        )
        let body = try encoder.encode(payload)
        return try await perform(path: "/simulate-purchase", method: "POST", bodyData: body)
    }

    func revertAction(actionId: String) async throws -> RevertResponse {
        try await perform(path: "/revert/\(actionId)", method: "POST")
    }

    func updateTrustMode(_ mode: TrustMode) async throws -> StateResponse {
        let body = try encoder.encode(TrustModeRequest(trustMode: mode))
        return try await perform(path: "/trust-mode", method: "POST", bodyData: body)
    }

    func scheduleEMandate(
        amountPaisa: Int,
        targetEnvelope: EnvelopeName,
        oneTimePinVerified: Bool
    ) async throws -> EMandateResponse {
        let payload = ScheduleEMandateRequest(
            amountPaisa: amountPaisa,
            targetEnvelope: targetEnvelope,
            oneTimePinVerified: oneTimePinVerified
        )
        let body = try encoder.encode(payload)
        return try await perform(path: "/emandate/schedule", method: "POST", bodyData: body)
    }

    func executeEMandate(mandateId: String, simulateHoursElapsed: Int = 0) async throws -> EMandateResponse {
        let body = try encoder.encode(ExecuteEMandateRequest(simulateHoursElapsed: simulateHoursElapsed))
        return try await perform(path: "/emandate/\(mandateId)/execute", method: "POST", bodyData: body)
    }

    func skipEMandate(mandateId: String) async throws -> EMandateResponse {
        try await perform(path: "/emandate/\(mandateId)/skip", method: "POST")
    }

    func updateMandateSettings(capPaisa: Int? = nil, paused: Bool? = nil) async throws -> StateResponse {
        let body = try encoder.encode(MandateSettingsRequest(autopayCapPaisa: capPaisa, paused: paused))
        return try await perform(path: "/mandate-settings", method: "POST", bodyData: body)
    }

    // TEMP(new-user-testing): developer endpoints for switching test states.
    func devLoadDemo() async throws -> StateResponse {
        try await perform(path: "/dev/load-demo", method: "POST")
    }

    func devResetNewUser() async throws -> StateResponse {
        try await perform(path: "/dev/reset-new-user", method: "POST")
    }
}
