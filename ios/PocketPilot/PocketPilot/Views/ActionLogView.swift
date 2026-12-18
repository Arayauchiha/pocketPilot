import SwiftUI

struct ActionLogView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    var body: some View {
        NavigationStack {
            Group {
                if let wallet = viewModel.wallet {
                    if wallet.actionLog.isEmpty {
                        ContentUnavailableView(
                            "No Actions Yet",
                            systemImage: "clock.arrow.circlepath",
                            description: Text("AI shifts, spends, and e-mandate actions appear here.")
                        )
                    } else {
                        List {
                            ForEach(wallet.actionLog.reversed()) { entry in
                                actionRow(entry)
                            }
                        }
                    }
                } else {
                    ProgressView("Loading action log...")
                }
            }
            .navigationTitle("Action Log")
            .refreshable {
                await viewModel.refreshState()
            }
        }
    }

    @ViewBuilder
    private func actionRow(_ entry: ActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entry.actionType)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)

                Text(entry.trustMode.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                if entry.reverted {
                    Text("REVERTED")
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                }
            }

            Text(entry.description)
                .font(.subheadline)

            if !entry.deltasPaisa.isEmpty {
                let deltaText = entry.deltasPaisa
                    .sorted(by: { $0.key < $1.key })
                    .map { key, val in
                        let sign = val > 0 ? "+" : ""
                        return "\(key): \(sign)\(CurrencyFormatter.formatINR(paisa: val))"
                    }
                    .joined(separator: "  •  ")
                Text(deltaText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if entry.reversible && !entry.reverted {
                Button {
                    Task {
                        await viewModel.revertAction(actionId: entry.actionId)
                    }
                } label: {
                    Label("1-Tap Revert", systemImage: "arrow.uturn.backward.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isLoading)
            }
        }
        .padding(.vertical, 4)
    }
}
