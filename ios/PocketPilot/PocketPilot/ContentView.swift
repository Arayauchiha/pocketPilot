import SwiftUI

enum AppTab: Hashable {
    case home
    case pay
    case log
    case controls
    case pilot
}

struct ContentView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if viewModel.isOnboarded {
                mainTabs
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else if viewModel.wallet != nil {
                // New user: nothing to show until they tell us about their month.
                WelcomeView {
                    viewModel.selectedTab = .home
                }
                .transition(.opacity)
            } else if viewModel.hasLoadedOnce && !viewModel.isLoading {
                ConnectionErrorView()
                    .transition(.opacity)
            } else {
                LaunchView()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: viewModel.isOnboarded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: viewModel.wallet == nil)
        .task {
            if viewModel.wallet == nil {
                await viewModel.loadInitialData()
            }
        }
    }

    private var mainTabs: some View {
        @Bindable var viewModel = viewModel

        return TabView(selection: $viewModel.selectedTab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                HomeView()
            }

            Tab("Pay", systemImage: "qrcode.viewfinder", value: AppTab.pay) {
                PayCheckView()
            }

            Tab("Log", systemImage: "clock.arrow.circlepath", value: AppTab.log) {
                ActionLogView()
            }

            Tab("Rules", systemImage: "dial.medium", value: AppTab.controls) {
                ControlsView()
            }

            Tab(value: AppTab.pilot, role: .search) {
                PilotChatView()
            } label: {
                Label("Pilot AI", systemImage: "sparkles")
            }
        }
        .tint(PP.accent)
    }
}

private struct LaunchView: View {
    var body: some View {
        VStack(spacing: 16) {
            (Text("Pocket").foregroundStyle(PP.ink) + Text("Pilot").foregroundStyle(PP.blue))
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
            ProgressView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PP.blueSoft.ignoresSafeArea())
    }
}

private struct ConnectionErrorView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    var body: some View {
        VStack(spacing: 16) {
            PPIconBadge(systemName: "wifi.exclamationmark", tint: PP.warning, size: 64)
            Text("Can't reach PocketPilot")
                .font(.title3.bold())
                .foregroundStyle(PP.ink)
            Text(viewModel.errorMessage ?? "Check that the backend is running, then try again.")
                .font(.subheadline)
                .foregroundStyle(PP.textSecondary)
                .multilineTextAlignment(.center)
            Button("Try again") {
                Task { await viewModel.loadInitialData() }
            }
            .buttonStyle(PPPrimaryButtonStyle())
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PP.background.ignoresSafeArea())
    }
}

#Preview {
    ContentView()
        .environment(PocketPilotViewModel())
}
