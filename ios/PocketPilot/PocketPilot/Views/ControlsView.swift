import SwiftUI

struct ControlsView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var dialNamespace

    @State private var capRupees: Double = 15_000
    @State private var reloadText = "4750"
    @State private var reloadEnvelope: EnvelopeName = .food
    @State private var busyMandateId: String?
    @State private var toast: String?
    @State private var showRevokeConsentConfirm = false
    @FocusState private var reloadFocused: Bool

    @AppStorage("alerts.push") private var alertPush = true
    @AppStorage("alerts.sms") private var alertSMS = true
    @AppStorage("alerts.whatsapp") private var alertWhatsApp = false

    var body: some View {
        @Bindable var vm = viewModel

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error = viewModel.errorMessage {
                        PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                    }

                    if let wallet = viewModel.wallet {
                        trustDial(wallet)
                        dpdpConsentCard(wallet)
                        autoPayCard(wallet)
                        reloadsCard(wallet)
                        kycCard(wallet)
                    } else {
                        ProgressView("Loading your settings…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    }

                    DisclosureGroup("Developer & Demo Tools") {
                        developerCard(baseURL: $vm.baseURL)
                            .padding(.top, 8)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PP.textSecondary)
                    .ppCard(padding: 14)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(PP.background.ignoresSafeArea())
            .navigationTitle("Autopilot")
            .safeAreaInset(edge: .bottom) {
                if let toast {
                    Label(toast, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PP.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(PP.hairline, lineWidth: 0.5))
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { reloadFocused = false }
                }
            }
            .onAppear(perform: syncCap)
            .onChange(of: viewModel.wallet?.autopayCapPaisa) { _, _ in syncCap() }
            .onChange(of: reloadText) { _, newValue in
                let digits = String(newValue.filter(\.isNumber).prefix(5))
                if digits != newValue { reloadText = digits }
            }
        }
    }

    private func syncCap() {
        if let cap = viewModel.wallet?.autopayCapPaisa {
            capRupees = Double(cap / 100)
        }
    }

    // MARK: - Trust Dial

    private func trustDial(_ wallet: WalletState) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Trust Dial")
                    .font(.headline)
                    .foregroundStyle(PP.ink)
                Text("Start small. Turn it up when you trust it.")
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }

            HStack(spacing: 8) {
                ForEach(TrustMode.allCases) { mode in
                    dialTile(mode, selected: wallet.trustMode == mode)
                }
            }
            .padding(4)
            .background(PP.blueSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.details(for: wallet.trustMode), id: \.self) { line in
                    Label(line, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(PP.ink)
                        .labelStyle(TintedIconLabelStyle(tint: PP.success))
                }
            }
            .id(wallet.trustMode)
            .transition(.opacity)

            if wallet.trustMode != .advise && !(wallet.goals ?? []).isEmpty {
                Button {
                    Task {
                        await viewModel.runAutoSweep()
                        if viewModel.errorMessage == nil {
                            showToast("Pilot swept spare cash to your goal")
                        }
                    }
                } label: {
                    Label("Run Pilot Goal Sweep Now", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(PPSecondaryButtonStyle())
                .disabled(viewModel.isLoading)
            }
        }
        .ppCard()
        .animation(reduceMotion ? nil : .snappy, value: wallet.trustMode)
    }

    private func dialTile(_ mode: TrustMode, selected: Bool) -> some View {
        Button {
            guard !selected else { return }
            Task {
                await viewModel.setTrustMode(mode)
                if viewModel.errorMessage == nil { showToast("Trust Dial set to \(mode.displayName)") }
            }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: mode.symbolName)
                    .font(.title3.weight(.semibold))
                Text(mode.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(selected ? Color.white : PP.ink)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(PP.heroGradient)
                        .matchedGeometryEffect(id: "dial", in: dialNamespace)
                        .shadow(color: PP.navy.opacity(0.25), radius: 8, x: 0, y: 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func details(for mode: TrustMode) -> [String] {
        switch mode {
        case .advise:
            return [
                "Suggests which envelope each payment belongs to",
                "Warns you before big or risky spends",
                "Never moves money on its own",
            ]
        case .copilot:
            return [
                "Sorts payments into envelopes for you",
                "Covers small shortfalls from Buffer, never your goal",
                "Every move can be undone in AI Log",
            ]
        case .autopilot:
            return [
                "Everything Co-pilot does",
                "Schedules wallet reloads within your limit",
                "Always gives 24-hour notice before any bank debit",
            ]
        }
    }

    // MARK: - UPI AutoPay

    private func autoPayCard(_ wallet: WalletState) -> some View {
        let paused = wallet.mandatePaused
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: "arrow.triangle.2.circlepath", tint: PP.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("UPI AutoPay")
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                    Text("Reloads your wallet from your bank")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }
                Spacer()
                PPChip(
                    text: paused ? "Paused" : "Active",
                    systemImage: paused ? "pause.fill" : "checkmark.circle.fill",
                    tint: paused ? PP.warning : PP.success
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Limit per reload")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PP.ink)
                    Spacer()
                    Text(CurrencyFormatter.formatINR(paisa: Int(capRupees) * 100))
                        .font(.title3.bold())
                        .foregroundStyle(PP.ink)
                        .contentTransition(.numericText())
                }
                Slider(value: $capRupees, in: 500...15_000, step: 500, onEditingChanged: { editing in
                    guard !editing else { return }
                    let newCap = Int(capRupees) * 100
                    guard newCap != wallet.autopayCapPaisa else { return }
                    Task {
                        await viewModel.updateMandateSettings(capPaisa: newCap)
                        if viewModel.errorMessage == nil {
                            showToast("Limit set to \(CurrencyFormatter.formatINR(paisa: newCap)) per reload")
                        }
                    }
                })
                .tint(PP.accent)
                .accessibilityValue(CurrencyFormatter.formatINR(paisa: Int(capRupees) * 100))
                HStack {
                    Text("₹500")
                    Spacer()
                    Text("₹15,000")
                }
                .font(.caption2)
                .foregroundStyle(PP.textSecondary)
            }

            Label("Reloads up to ₹15,000 go through without a UPI PIN under RBI's e-mandate rules. Rent and bills never leave your bank.", systemImage: "building.columns")
                .font(.caption)
                .foregroundStyle(PP.textSecondary)

            Button {
                Task {
                    await viewModel.updateMandateSettings(paused: !paused)
                    if viewModel.errorMessage == nil {
                        showToast(paused ? "AutoPay resumed" : "AutoPay paused")
                    }
                }
            } label: {
                Label(paused ? "Resume AutoPay" : "Pause AutoPay", systemImage: paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(PPSecondaryButtonStyle())
            .disabled(viewModel.isLoading)
        }
        .ppCard()
    }

    // MARK: - DPDP Act & AA Data Consent

    private func dpdpConsentCard(_ wallet: WalletState) -> some View {
        let granted = wallet.aaConsentGranted ?? true
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                PPIconBadge(systemName: "hand.raised.shield.fill", tint: granted ? PP.success : PP.warning, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DPDP Act · Data Consent")
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                    Text(granted ? "Read-only 30-day AA feed active" : "AA transaction access revoked")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }
                Spacer()
            }

            Toggle("Allow AI to read 30-day UPI history", isOn: Binding(
                get: { granted },
                set: { newVal in
                    if newVal {
                        Task {
                            await viewModel.setAAConsent(true)
                            if viewModel.errorMessage == nil {
                                showToast("DPDP consent granted")
                            }
                        }
                    } else {
                        showRevokeConsentConfirm = true
                    }
                }
            ))
            .font(.subheadline)
            .tint(PP.success)
            .confirmationDialog(
                "Pause 30-day UPI analysis?",
                isPresented: $showRevokeConsentConfirm,
                titleVisibility: .visible
            ) {
                Button("Pause Access", role: .destructive) {
                    Task {
                        await viewModel.setAAConsent(false)
                        if viewModel.errorMessage == nil {
                            showToast("AA data access revoked")
                        }
                    }
                }
                Button("Keep Enabled", role: .cancel) {}
            } message: {
                Text("Pilot AI will stop reading your transaction history until you turn this back on.")
            }

            Text("Under India's DPDP Act, you can revoke ReBIT Account Aggregator access anytime. Core wallet math still works without it.")
                .font(.caption2)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard()
    }

    // MARK: - Wallet reloads

    private func reloadsCard(_ wallet: WalletState) -> some View {
        let pending = wallet.pendingTopups.filter { $0.status == .pendingNotice || $0.status == .executable }
        let finished = wallet.pendingTopups.filter { $0.status == .completed || $0.status == .cancelled }.suffix(3).reversed()
        let reloadPaisa = (Int(reloadText) ?? 0) * 100
        let overLimit = reloadPaisa > wallet.autopayCapPaisa

        return VStack(alignment: .leading, spacing: 14) {
            PPSectionHeader(title: "Wallet reloads")

            if pending.isEmpty && finished.isEmpty {
                Text("No reloads scheduled.")
                    .font(.footnote)
                    .foregroundStyle(PP.textSecondary)
            }

            ForEach(pending) { mandate in
                pendingRow(mandate)
            }

            ForEach(Array(finished)) { mandate in
                HStack {
                    Text("\(CurrencyFormatter.formatINR(paisa: mandate.amountPaisa)) to \(mandate.targetEnvelope.displayName)")
                        .font(.subheadline)
                        .foregroundStyle(PP.textSecondary)
                    Spacer()
                    if mandate.status == .completed {
                        PPChip(text: "Done", systemImage: "checkmark", tint: PP.success)
                    } else {
                        PPChip(text: "Skipped", systemImage: "forward.end", tint: PP.textSecondary)
                    }
                }
            }

            Rectangle()
                .fill(PP.hairline)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 10) {
                Text("Schedule a reload")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PP.ink)

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Text("₹")
                            .foregroundStyle(PP.textSecondary)
                        TextField("Amount", text: $reloadText)
                            .keyboardType(.numberPad)
                            .focused($reloadFocused)
                            .accessibilityLabel("Reload amount in rupees")
                    }
                    .font(.headline)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(PP.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Menu {
                        Picker("Envelope", selection: $reloadEnvelope) {
                            ForEach(EnvelopeName.allCases) { name in
                                Label(name.displayName, systemImage: name.symbolName).tag(name)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: reloadEnvelope.symbolName)
                            Text(reloadEnvelope.displayName)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(reloadEnvelope.tint)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(reloadEnvelope.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .accessibilityLabel("Reload into \(reloadEnvelope.displayName)")
                }

                if wallet.mandatePaused {
                    Text("Resume AutoPay to schedule reloads.")
                        .font(.caption)
                        .foregroundStyle(PP.warning)
                } else if overLimit {
                    Text("That's above your \(CurrencyFormatter.formatINR(paisa: wallet.autopayCapPaisa)) limit per reload.")
                        .font(.caption)
                        .foregroundStyle(PP.warning)
                } else {
                    Text("You'll get a notice 24 hours before your bank is debited, with an option to skip.")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }

                Button {
                    reloadFocused = false
                    Task {
                        await viewModel.scheduleEMandate(
                            amountPaisa: reloadPaisa,
                            targetEnvelope: reloadEnvelope,
                            pinVerified: true
                        )
                        if viewModel.errorMessage == nil { showToast("Reload scheduled · 24h notice sent") }
                    }
                } label: {
                    Label("Schedule reload", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(PPPrimaryButtonStyle())
                .disabled(viewModel.isLoading || reloadPaisa <= 0 || overLimit || wallet.mandatePaused)
            }
        }
        .ppCard()
    }

    private func pendingRow(_ mandate: EMandateTopUp) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: "calendar.badge.clock", tint: PP.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(CurrencyFormatter.formatINR(paisa: mandate.amountPaisa)) to \(mandate.targetEnvelope.displayName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PP.ink)
                    if let date = PPDate.parse(mandate.scheduledDebitAt) {
                        Text("Bank debit \(date.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(PP.textSecondary)
                    }
                }
                Spacer()
                Menu {
                    Button {
                        Task { await execute(mandate, hours: 24, message: "Reload done · wallet topped up") }
                    } label: {
                        Label("Fast-forward 24h and debit", systemImage: "forward.fill")
                    }
                    Button {
                        Task { await execute(mandate, hours: 1, message: "Debited") }
                    } label: {
                        Label("Try debiting early (RBI blocks it)", systemImage: "exclamationmark.shield")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(PP.textSecondary)
                }
                .accessibilityLabel("Demo actions")
            }

            HStack(spacing: 8) {
                PPChip(text: "24h notice sent", systemImage: "bell.badge.fill", tint: PP.warning)
                    .fixedSize()
                Spacer()
                if busyMandateId == mandate.mandateId {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task {
                            busyMandateId = mandate.mandateId
                            await viewModel.skipEMandate(mandateId: mandate.mandateId)
                            busyMandateId = nil
                            if viewModel.errorMessage == nil { showToast("Skipped · nothing leaves your bank") }
                        }
                    } label: {
                        Label("Skip", systemImage: "forward.end.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(PP.accent)
                            .background(PP.blueSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(PP.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func execute(_ mandate: EMandateTopUp, hours: Int, message: String) async {
        busyMandateId = mandate.mandateId
        await viewModel.executeEMandate(mandateId: mandate.mandateId, simulateHoursElapsed: hours)
        busyMandateId = nil
        if viewModel.errorMessage == nil { showToast(message) }
    }

    // MARK: - KYC

    private func kycCard(_ wallet: WalletState) -> some View {
        let isFull = wallet.kycLevel == .fullKYC
        let ratio = min(1, Double(wallet.walletBalancePaisa) / Double(wallet.kycLevel.capPaisa))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: isFull ? "checkmark.seal.fill" : "person.text.rectangle", tint: isFull ? PP.success : PP.warning, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isFull ? "Full-KYC wallet" : "Min-KYC wallet")
                        .font(.headline)
                        .foregroundStyle(PP.ink)
                    Text("Paytm Wallet balance limit")
                        .font(.caption)
                        .foregroundStyle(PP.textSecondary)
                }
                Spacer()
                PPChip(text: isFull ? "Verified" : "Basic", tint: isFull ? PP.success : PP.warning)
            }

            ProgressView(value: ratio)
                .tint(PP.accent)

            HStack {
                Text("\(CurrencyFormatter.formatINR(paisa: wallet.walletBalancePaisa)) in wallet")
                Spacer()
                Text("Limit \(CurrencyFormatter.formatINR(paisa: wallet.kycLevel.capPaisa))")
            }
            .font(.caption)
            .foregroundStyle(PP.textSecondary)

            if !isFull {
                Label("Goals above ₹10,000 need Full-KYC. A quick Video KYC raises your limit to ₹2,00,000.", systemImage: "video.fill")
                    .font(.caption)
                    .foregroundStyle(PP.warning)
            }

            Label("Wallet money earns no interest (RBI rule), so PocketPilot is built for short-term goals.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard()
    }

    // MARK: - Alerts

    private var alertsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Alerts")
                    .font(.headline)
                    .foregroundStyle(PP.ink)
                Text("RBI pre-debit notices always reach you. Pick extra places to get them.")
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
            }
            alertToggle("Push notifications", icon: "bell.fill", isOn: $alertPush)
            alertToggle("SMS", icon: "message.fill", isOn: $alertSMS)
            alertToggle("WhatsApp", icon: "phone.bubble.fill", isOn: $alertWhatsApp)
            Text("Saved on this phone.")
                .font(.caption2)
                .foregroundStyle(PP.textSecondary)
        }
        .ppCard()
    }

    private func alertToggle(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                PPIconBadge(systemName: icon, tint: PP.accent, size: 32)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(PP.ink)
            }
        }
        .tint(PP.accent)
    }

    // MARK: - Developer

    private func developerCard(baseURL: Binding<String>) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Backend URL", text: baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.footnote.monospaced())
                    .padding(12)
                    .background(PP.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button("Reconnect") {
                    Task { await viewModel.loadInitialData() }
                }
                .buttonStyle(PPSecondaryButtonStyle())
                // TEMP(new-user-testing): wipes the backend back to a brand-new user.
                Button("Start over as a new user") {
                    Task { await viewModel.resetToNewUser() }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(PP.accent)
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 10)
        } label: {
            Label("Backend connection", systemImage: "server.rack")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PP.textSecondary)
        }
        .tint(PP.textSecondary)
        .ppCard(padding: 14)
    }

    // MARK: - Toast

    private func showToast(_ text: String) {
        withAnimation(reduceMotion ? nil : .snappy) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(reduceMotion ? nil : .snappy) { toast = nil }
        }
    }
}

/// Label style that colours only the icon.
private struct TintedIconLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

#Preview {
    ControlsView()
        .environment(PocketPilotViewModel())
}
