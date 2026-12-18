import SwiftUI

/// First screen for a new user. PocketPilot can't build envelopes or goals until the
/// user tells us about their month, so the tabs stay hidden until setup is done.
struct WelcomeView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Called once a plan exists (AI setup finished, or demo chosen).
    var onFinished: () -> Void

    @State private var showSetup = false
    @State private var glow = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let error = viewModel.errorMessage, !showSetup {
                    PPErrorBanner(message: error) { viewModel.errorMessage = nil }
                }
                promptCard
                trustRow
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(background)
        .safeAreaInset(edge: .top, spacing: 0) {
            // Keeps scrolled text from sliding under the status bar.
            Color.clear
                .frame(height: 0)
                .background(PP.blueSoft.ignoresSafeArea(edges: .top))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                aiButton
                demoLink
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .background(.bar)
        }
        .sheet(isPresented: $showSetup) {
            AISetupSheet(onComplete: onFinished)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
        }
    }

    // MARK: - Pieces

    private var background: some View {
        ZStack(alignment: .top) {
            PP.background
            LinearGradient(colors: [PP.blueSoft, PP.background], startPoint: .top, endPoint: .bottom)
                .frame(height: 420)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            (Text("Pocket").foregroundStyle(PP.ink) + Text("Pilot").foregroundStyle(PP.blue))
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .accessibilityLabel("PocketPilot")
            Text("Your Paytm Wallet, managed by AI")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PP.accent)
            Text("Before we can build your plan, we need to know how your month looks.")
                .font(.title3.weight(.semibold))
                .foregroundStyle(PP.ink)
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tell us, in your own words, about your money. Write it like you'd text a friend, in English or Hinglish. The more you share, the better your goals, envelopes and daily limit will be.")
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 14) {
                ForEach(SetupTopic.all) { topic in
                    HStack(alignment: .top, spacing: 12) {
                        PPIconBadge(systemName: topic.icon, tint: topic.tint, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(topic.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PP.ink)
                            Text(topic.detail)
                                .font(.footnote)
                                .foregroundStyle(PP.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("For example", systemImage: "quote.opening")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PP.accent)
                Text("“\(AISetupSheet.exampleMessage)”")
                    .font(.footnote)
                    .italic()
                    .foregroundStyle(PP.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PP.blueSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .ppCard()
    }

    private var aiButton: some View {
        Button {
            showSetup = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(PP.accent)
                    .frame(width: 52, height: 52)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .scaleEffect(glow ? 1.06 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tell PocketPilot about your month")
                        .font(.headline)
                    Text("Takes about a minute")
                        .font(.caption)
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .padding(12)
            .padding(.trailing, 6)
            .background(PP.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: PP.navy.opacity(glow ? 0.35 : 0.2), radius: glow ? 16 : 10, x: 0, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Set up with AI. Tell PocketPilot about your month.")
    }

    private var trustRow: some View {
        HStack(alignment: .top, spacing: 10) {
            trustItem(icon: "building.columns.fill", text: "Rent & bills stay in your bank")
            trustItem(icon: "function", text: "AI reads, the engine does the maths")
            trustItem(icon: "arrow.uturn.backward.circle.fill", text: "Every AI move can be undone")
        }
    }

    private func trustItem(icon: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(PP.accent)
            Text(text)
                .font(.caption2)
                .multilineTextAlignment(.center)
                .foregroundStyle(PP.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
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
