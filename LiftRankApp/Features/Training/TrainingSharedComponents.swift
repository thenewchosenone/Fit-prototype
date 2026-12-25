import SwiftUI

struct TrackerMessageCard: View {
    let title: String
    let message: String

    var body: some View {
        LiftCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TodayWorkoutLaunchCard: View {
    @EnvironmentObject private var appState: AppState
    let planName: String
    let week: WorkoutWeek
    let session: WorkoutSession
    let eyebrow: String
    let actionTitle: String
    let scheduledDate: Date?
    let onStart: () -> Void

    init(
        planName: String,
        week: WorkoutWeek,
        session: WorkoutSession,
        eyebrow: String = "TODAY'S WORKOUT",
        actionTitle: String = "Start Workout",
        scheduledDate: Date? = nil,
        onStart: @escaping () -> Void
    ) {
        self.planName = planName
        self.week = week
        self.session = session
        self.eyebrow = eyebrow
        self.actionTitle = actionTitle
        self.scheduledDate = scheduledDate
        self.onStart = onStart
    }

    var body: some View {
        let prescriptions = appState.prescriptions(for: session)
        let exerciseCount = prescriptions.count
        let setCount = prescriptions.reduce(0) { $0 + $1.sets }
        let day = scheduledDate.map { LiftTimeFormatter.shortDateNoTime($0) } ?? session.day

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(eyebrow)
                    .font(.caption.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(Color.liftAccentText)
                Text(session.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color.liftText)
                    .accessibilityAddTraits(.isHeader)
                Text("\(planName) · \(week.title) · \(day)")
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)
            }
            .fixedSize(horizontal: false, vertical: true)

            Text(exerciseCount == 0
                 ? "No exercises yet. Build the workout as you train."
                 : "\(exerciseCount) \(exerciseCount == 1 ? "exercise" : "exercises") · \(setCount) planned \(setCount == 1 ? "set" : "sets")")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)

            Button(action: onStart) {
                HStack(spacing: 8) {
                    Text(actionTitle)
                    Image(systemName: "arrow.right")
                        .accessibilityHidden(true)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(LiftCompactProminentButtonStyle())
            .accessibilityIdentifier("training.today.startScheduledWorkout")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftSurface()
    }
}

struct ActiveWorkoutResumeCard: View {
    @EnvironmentObject private var appState: AppState
    let workout: ActiveWorkoutState
    let onResume: () -> Void

    var body: some View {
        Button(action: onResume) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 12) {
                    Image(systemName: workout.pausedAt == nil ? "waveform.path.ecg" : "pause.fill")
                        .font(LiftTypography.cardTitle)
                        .foregroundStyle(Color.liftOnGreen)
                        .frame(width: 44, height: 44)
                        .background(Color.liftGreen)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(workout.pausedAt == nil ? "ACTIVE WORKOUT" : "PAUSED WORKOUT")
                            .font(.caption2.weight(.bold))
                            .tracking(1)
                            .foregroundStyle(Color.liftGreen)
                        Text(workout.name)
                            .font(LiftTypography.cardTitle)
                            .foregroundStyle(Color.liftText)
                    }
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.liftAccentText)
                }

                HStack {
                    Label("\(workout.exercises.count) exercises", systemImage: "dumbbell.fill")
                    Spacer()
                    Label("\(appState.activeWorkoutCompletedWorkingSetCount) sets logged", systemImage: "checkmark.circle.fill")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftMuted)
            }
            .padding(14)
            .background(Color.liftGreen.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.liftGreen.opacity(0.35), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume active workout, \(workout.name)")
    }
}
