import SwiftUI

@main
struct PocketPilotApp: App {
    @State private var viewModel = PocketPilotViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(viewModel)
        }
    }
}
