import SwiftUI

struct GoalDetailView: View {
    @Environment(PocketPilotViewModel.self) private var viewModel

    let goalId: String

    @State private var showFundSheet = false

    private var goal: GoalItem? {
        viewModel.wallet?.goals?.first(where: { $0.goalId == goalId })
    }

    private var contributions: [ActionLogEntry] {
        guard let goal, let log = viewModel.wallet?.actionLog else { return [] }
        return log.reversed().filter { entry in
            !entry.reverted && (
                entry.actionType == "GOAL_CREATED"
                || entry.description.localizedCaseInsensitiveContains(goal.name)
                || (entry.deltasPaisa["GOAL_POCKET"] ?? 0) > 0
                || (entry.deltasPaisa["BANK_VAULT_OVERFLOW"] ?? 0) > 0
            )
        }
    }

    var body: some View {
        Group {
            if let goal {
                let isComplete = goal.savedPaisa >= goal.targetAmountPaisa
                let percent = Int((goal.progress * 100).rounded())

                List {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 14) {
                                Image("GoalVaultArt")
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(percent)%")
                                        .font(.system(size: 36, weight: .bold, design: .rounded))
                                        .foregroundStyle(isComplete ? PP.success : PP.ink)
                                    Text("\(CurrencyFormatter.formatINR(paisa: goal.savedPaisa)) of \(CurrencyFormatter.formatINR(paisa: goal.targetAmountPaisa))")
                                        .font(.subheadline)
                                        .foregroundStyle(PP.textSecondary)
                                }

                                Spacer()

                                if isComplete {
                                    PPChip(text: "Reached", systemImage: "checkmark.seal.fill", tint: PP.success)
                                }
                            }

                            ProgressView(value: goal.progress)
                                .tint(PP.success)

                            HStack {
                                Label("Target: \(goal.targetDate)", systemImage: "calendar")
                                Spacer()
                                if isComplete {
                                    Text("Goal complete!")
                                        .foregroundStyle(PP.success)
                                        .bold()
                                } else {
                                    Text("Save \(CurrencyFormatter.formatINR(paisa: goal.dailySavingNeededPaisa))/day")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(PP.textSecondary)
                        }
                        .padding(.vertical, 6)
                    }

                    Section {
                        if isComplete {
                            Label("This goal is 100% funded. No further funds needed.", systemImage: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(PP.success)
                        } else {
                            Button {
                                showFundSheet = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Label("Add ₹ to \(goal.name)", systemImage: "plus.circle.fill")
                                        .fontWeight(.semibold)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(PP.success)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        }
                    }

                    Section("How you reached \(percent)%") {
                        if contributions.isEmpty {
                            Text("No contributions recorded yet.")
                                .font(.footnote)
                                .foregroundStyle(PP.textSecondary)
                        } else {
                            ForEach(contributions) { entry in
                                HStack(alignment: .top, spacing: 12) {
                                    PPIconBadge(
                                        systemName: entry.actionType == "GOAL_CREATED" ? "sparkles" : "arrow.up.right.circle.fill",
                                        tint: PP.success,
                                        size: 34
                                    )
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.actionType == "ONBOARDING_ALLOCATION" ? "Initial Goal Pocket allocation" : entry.description)
                                            .font(.subheadline)
                                            .foregroundStyle(PP.ink)
                                        if let dt = PPDate.parse(entry.timestamp) {
                                            Text(dt.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(PP.textSecondary)
                                        }
                                    }
                                    Spacer()
                                    let added = (entry.deltasPaisa["GOAL_POCKET"] ?? 0) + (entry.deltasPaisa["BANK_VAULT_OVERFLOW"] ?? 0)
                                    if added > 0 {
                                        Text("+\(CurrencyFormatter.formatINR(paisa: added))")
                                            .font(.subheadline.bold())
                                            .foregroundStyle(PP.success)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(goal.name)
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showFundSheet) {
                    FundGoalSheet(goal: goal)
                }
            } else {
                ContentUnavailableView("Goal not found", systemImage: "target")
            }
        }
    }
}
