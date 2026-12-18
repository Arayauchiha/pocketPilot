import SwiftUI

struct ContentView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("Home", systemImage: "wallet.bifold")
                }

            PayCheckView()
                .tabItem {
                    Label("Pay Check", systemImage: "brain.head.profile")
                }

            ActionLogView()
                .tabItem {
                    Label("Action Log", systemImage: "clock.arrow.circlepath")
                }

            ControlsView()
                .tabItem {
                    Label("Controls", systemImage: "slider.horizontal.3")
                }
        }
        .task {
            if viewModel.wallet == nil {
                await viewModel.loadInitialData()
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(PocketPilotViewModel())
}
