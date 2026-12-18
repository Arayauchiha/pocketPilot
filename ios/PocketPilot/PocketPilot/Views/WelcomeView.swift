import SwiftUI

/// First screen for a new user. Clean, illustrated introduction before AI onboarding.
struct WelcomeView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    /// Called once a plan exists (AI setup finished, or demo chosen).
    var onFinished: () -> Void

    @State private var showSetup = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let error = viewModel.errorMessage, !showSetup {
                    PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                }
                mascotShowcase
                highlightsCard
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                aiButton
                demoLink
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
        .sheet(isPresented: $showSetup) {
            AISetupSheet(onComplete: onFinished)
        }
    }

    // MARK: - Pieces

    private var background: some View {
        ZStack(alignment: .top) {
            PP.background
            LinearGradient(colors: [PP.blueSoft, PP.background], startPoint: .top, endPoint: .bottom)
                .frame(height: 380)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            (Text("Pocket").foregroundStyle(PP.ink) + Text("Pilot").foregroundStyle(PP.blue))
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .accessibilityLabel("PocketPilot")

            Text("Your Paytm Wallet, managed by AI")
                .font(.title3.weight(.semibold))
                .foregroundStyle(PP.ink)

            Text("Speak or type in Hinglish. Pilot locks your rent, learns your 30-day habits, and protects your goals.")
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var mascotShowcase: some View {
        HStack(spacing: 16) {
            Image("FoodArt")
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .offset(y: 12)

            Image("PilotMascot")
                .resizable()
                .scaledToFill()
                .frame(width: 96, height: 96)
                .clipShape(Circle())
                .overlay(Circle().stroke(PP.accent.opacity(0.3), lineWidth: 2))

            Image("GoalVaultArt")
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .offset(y: 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityHidden(true)
    }

    private var highlightsCard: some View {
        VStack(spacing: 0) {
            featureRow(
                asset: "EssentialsArt",
                title: "Bills stay locked in Bank",
                detail: "Rent, Wi-Fi, and an emergency cushion never leak into daily spending."
            )
            Divider().padding(.leading, 68)
            featureRow(
                asset: "LifestyleArt",
                title: "Smart daily envelopes",
                detail: "AI reads your 30-day UPI history and spots late-night impulse spends."
            )
            Divider().padding(.leading, 68)
            featureRow(
                asset: "GoalVaultArt",
                title: "Goals protected automatically",
                detail: "Reality Checks before big spends and 1-tap undo on every AI move."
            )
        }
        .ppCard(padding: 0)
    }

    private func featureRow(asset: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(asset)
                .resizable()
                .scaledToFill()
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PP.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(PP.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var aiButton: some View {
        Button {
            showSetup = true
        } label: {
            Label("Tell Pilot about your month", systemImage: "mic.fill")
        }
        .buttonStyle(PPPrimaryButtonStyle())
        .accessibilityLabel("Set up with Pilot AI")
    }

    private var demoLink: some View {
        Button {
            // TEMP(new-user-testing): loads the demo student via /dev/load-demo.
            Task { await viewModel.loadDemo() }
        } label: {
            Text("Just looking? **Explore a demo student account**")
                .font(.footnote)
                .foregroundStyle(PP.textSecondary)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    WelcomeView(onFinished: {})
        .environment(PocketPilotViewModel())
}
