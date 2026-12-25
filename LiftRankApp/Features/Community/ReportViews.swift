import SwiftUI

struct ReportLiftView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNoteFocused: Bool
    let lift: LiftSubmission
    @State private var reason: LiftReportReason?
    @State private var note = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var reportSubmitted = false

    var body: some View {
        NavigationStack {
            AppBackground {
                Form {
                    Text("Report \(lift.exerciseName)").font(.subheadline.weight(.semibold))
                    Picker("Reason", selection: $reason) {
                        Text("Choose a reason").tag(nil as LiftReportReason?)
                        ForEach(LiftReportReason.allCases) { option in
                            Text(option.rawValue).tag(Optional(option))
                        }
                    }
                    Section("Details · Optional") {
                        TextField("Add details", text: $note, axis: .vertical)
                            .lineLimit(3...5)
                            .focused($isNoteFocused)
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ReportSubmitFooter(
                        isSubmitting: isSubmitting,
                        hasReason: reason != nil,
                        errorMessage: errorMessage,
                        identifier: "report.submit",
                        submit: submitReport
                    )
                }
            }
            .navigationTitle("Report Lift")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Report submitted", isPresented: $reportSubmitted) {
                Button("Done") { dismiss() }
            } message: {
                Text("Thanks. The report was sent for review.")
            }
        }
    }

    private func submitReport() {
        guard let reason, !isSubmitting else { return }
        isNoteFocused = false
        isSubmitting = true
        errorMessage = nil
        Task {
            if await appState.competitionStore.report(lift, reason: reason, note: note) {
                Haptics.warning()
                reportSubmitted = true
            } else {
                errorMessage = "The report could not be submitted. Try again."
                isSubmitting = false
            }
        }
    }
}

struct ReportProfileView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNoteFocused: Bool
    let profile: UserProfile
    @State private var reason: ProfileReportReason?
    @State private var note = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var reportSubmitted = false

    var body: some View {
        NavigationStack {
            AppBackground {
                Form {
                    Section {
                        Text("Report @\(profile.username) for content or behavior that violates the Lift Rivals community standards.")
                            .font(.subheadline)
                            .foregroundStyle(Color.liftMuted)
                    }
                    Picker("Reason", selection: $reason) {
                        Text("Choose a reason").tag(nil as ProfileReportReason?)
                        ForEach(ProfileReportReason.allCases) { option in
                            Text(option.rawValue).tag(Optional(option))
                        }
                    }
                    Section("Details · Optional") {
                        TextField("Add details", text: $note, axis: .vertical)
                            .lineLimit(3...5)
                            .focused($isNoteFocused)
                    }
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ReportSubmitFooter(
                        isSubmitting: isSubmitting,
                        hasReason: reason != nil,
                        errorMessage: errorMessage,
                        identifier: "profileReport.submit",
                        submit: submitReport
                    )
                }
            }
            .navigationTitle("Report Athlete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Report submitted", isPresented: $reportSubmitted) {
                Button("Done") { dismiss() }
            } message: {
                Text("Thanks. The report was sent for review.")
            }
        }
    }

    private func submitReport() {
        guard let reason, !isSubmitting else { return }
        isNoteFocused = false
        isSubmitting = true
        errorMessage = nil
        Task {
            if await appState.reportProfile(profile.id, reason: reason, note: note) {
                Haptics.warning()
                reportSubmitted = true
            } else {
                errorMessage = "The report could not be submitted. Try again."
                isSubmitting = false
            }
        }
    }
}

private struct ReportSubmitFooter: View {
    let isSubmitting: Bool
    let hasReason: Bool
    let errorMessage: String?
    let identifier: String
    let submit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color.liftRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: submit) {
                Text(isSubmitting ? "Submitting…" : "Submit Report")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiftCompactProminentButtonStyle())
            .accessibilityIdentifier(identifier)
            .disabled(isSubmitting || !hasReason)
        }
        .padding(.horizontal, LiftDesign.screenHorizontalPadding)
        .padding(.vertical, 8)
        .background(Color.liftBackground)
    }
}
