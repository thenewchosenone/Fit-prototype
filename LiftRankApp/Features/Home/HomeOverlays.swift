import SwiftUI

extension View {
    func homePanelStyle() -> some View {
        liftSurface()
    }
}

struct RecentPRSetContext {
    let workout: CompletedWorkout
    let exercise: WorkoutExerciseSnapshot
    let set: WorkoutSetLog
}

struct RecentPRDetailView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    private let initialLift: LiftSubmission
    @State private var authorizedLift: (key: String, lift: LiftSubmission)?
    @State private var playbackURL: URL?
    @State private var isResolvingPlayback = false
    @State private var setContext: RecentPRSetContext?
    @State private var hasResolvedSetContext = false
    @State private var playbackAttempt = UUID()

    init(lift: LiftSubmission) { initialLift = lift }

    private var accessKey: String {
        "\(appState.remotePresentationGeneration).\(appState.competitionStore.playbackAccessGeneration).\(appState.currentProfile.id).\(initialLift.playbackIdentity).\(appState.canPresentRemoteData).\(playbackAttempt)"
    }
    private var lift: LiftSubmission { authorizedLift?.lift ?? initialLift }
    private var currentPlaybackURL: URL? {
        guard authorizedLift?.key == accessKey,
              appState.competitionStore.isPlaybackProofCurrent(
                  lift, viewerID: appState.currentProfile.id,
                  generation: appState.competitionStore.playbackAccessGeneration
              ) else { return nil }
        return playbackURL
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if authorizedLift?.key == accessKey {
                        attemptHeader

                        if let playbackURL = currentPlaybackURL {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("PR video")
                                    .font(LiftTypography.cardTitle)
                                ManagedVideoPlayer(url: playbackURL)
                                    .frame(height: 260)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .padding(14)
                            .liftSurface()
                        } else if !lift.hasUnavailableStatus && isResolvingPlayback {
                            LiftCard {
                                HStack(spacing: 12) {
                                    ProgressView()
                                    Text("Preparing PR video…")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                        } else if !lift.hasUnavailableStatus &&
                                    (lift.videoAssetID != nil || lift.localVideoURL != nil || lift.remoteVideoURL != nil) {
                            LiftEmptyState(
                                title: "Video unavailable",
                                message: "The video could not be opened. Try this PR again after reconnecting.",
                                symbolName: "video.slash",
                                actionTitle: "Try again",
                                action: retryPlayback
                            )
                        }

                        if let setContext {
                            workoutSetCard(setContext)
                        } else if !lift.hasUnavailableStatus && hasResolvedSetContext && playbackURL == nil && lift.videoAssetID == nil &&
                                    lift.localVideoURL == nil && lift.remoteVideoURL == nil {
                            LiftEmptyState(
                                title: "Workout set unavailable",
                                message: "This PR was not linked to a completed workout and has no video attached.",
                                symbolName: "link.badge.plus"
                            )
                        }

                        attemptDetails
                        } else if isResolvingPlayback {
                            ProgressView("Checking lift access…")
                        } else {
                            LiftEmptyState(title: "Lift unavailable", message: "This lift can’t be opened.",
                                           symbolName: "exclamationmark.circle",
                                           actionTitle: "Retry", action: { playbackAttempt = UUID() })
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("PR details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
            .task(id: accessKey) {
                let key = accessKey
                isResolvingPlayback = true
                authorizedLift = nil
                playbackURL = nil
                setContext = nil
                hasResolvedSetContext = false
                defer { if !Task.isCancelled && key == accessKey { isResolvingPlayback = false } }
                guard appState.canPresentRemoteData, !appState.isBlocked(initialLift.userID) else { return }
                let current = appState.isDemoMode ? initialLift
                    : try? await appState.competitionStore.authorizedLiftForPresentation(initialLift)
                guard !Task.isCancelled, key == accessKey, let current else { return }
                authorizedLift = (key, current)
                let workouts = appState.completedWorkouts
                let viewerID = appState.currentProfile.id
                let generation = appState.competitionStore.playbackAccessGeneration
                let contextTask = Task.detached(priority: .userInitiated) {
                    Self.resolveSetContext(for: current, in: workouts)
                }
                async let playbackTask = appState.competitionStore.playbackURL(for: current)
                let context = await contextTask.value
                let url = await playbackTask
                guard !Task.isCancelled, key == accessKey else { return }
                setContext = context
                hasResolvedSetContext = true
                if appState.competitionStore.isPlaybackProofCurrent(current, viewerID: viewerID, generation: generation) {
                    playbackURL = url
                }
            }
        }
    }

    private func retryPlayback() {
        playbackURL = nil
        isResolvingPlayback = true
        Task {
            playbackURL = await appState.competitionStore.playbackURL(for: lift, forceRefresh: true)
            isResolvingPlayback = false
        }
    }

    private var attemptHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "trophy.fill")
                    .font(.headline)
                    .foregroundStyle(Color.liftGold)
                    .frame(width: 46, height: 46)
                    .background(Color.liftGold.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(lift.exerciseName)
                        .font(LiftTypography.cardTitle)
                    Text(LiftTimeFormatter.shortDateTime(lift.performedAt))
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Spacer()
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(MeasurementFormatting.formatWeight(lift.weight))
                    .font(.title2.weight(.semibold).monospacedDigit())
                Text(lift.unit.shortLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftMuted)
                Text(MeasurementFormatting.repetitionText(lift.repetitions, includeLabel: true))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftMuted)
            }

            VerificationBadge(evidenceStatus: lift.resolvedEvidenceStatus)
        }
        .padding(16)
        .liftSurface()
    }

    private func workoutSetCard(_ context: RecentPRSetContext) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("PR workout set")
                        .font(LiftTypography.cardTitle)
                    Text("\(context.workout.name) · \(LiftTimeFormatter.shortDateTime(context.workout.completedAt))")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Spacer()
                Image(systemName: "link.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.liftAccentText)
            }

            HStack(spacing: 12) {
                Text(context.set.isWarmup ? "W" : "\(context.set.setNumber)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.liftAccentText)
                    .frame(width: 34, height: 34)
                    .background(Color.liftBlue.opacity(0.12))
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(context.exercise.exerciseName)
                        .font(LiftTypography.rowEmphasis)
                    Text("Set \(context.set.setNumber)")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Text(MeasurementFormatting.workoutSetText(set: context.set, trackingKind: trackingKind(for: context.exercise)))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    if let rpe = context.set.rpe {
                        Text("RPE \(rpe)")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                }
            }
            .padding(12)
            .background(Color.liftCardRaised.opacity(0.65))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            NavigationLink {
                CompletedWorkoutDetailView(workout: context.workout, isPresentedModally: false)
                    .environmentObject(appState)
            } label: {
                Label("View full workout", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LiftSecondaryButtonStyle())
        }
        .padding(14)
        .liftSurface()
    }

    private var attemptDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Attempt details")
                .font(LiftTypography.cardTitle)
            if lift.bodyweightAtLift > 0 {
                detailRow("Bodyweight", MeasurementFormatting.formatBodyweight(lift.bodyweightAtLift, preferredUnit: appState.currentProfile.preferredUnit))
                detailRow("Relative strength", RankingFormatting.ratioText(lift.bodyweightMultiple))
            }
            if !lift.hasUnavailableStatus {
                detailRow("Evidence", lift.resolvedEvidenceStatus.displayName)
                detailRow("Review status", lift.resolvedModerationStatus.displayName)
            }
        }
        .padding(14)
        .liftSurface()
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(Color.liftMuted)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    nonisolated static func resolveSetContext(
        for lift: LiftSubmission,
        in workouts: [CompletedWorkout]
    ) -> RecentPRSetContext? {
        for workout in workouts where workout.linkedSubmissionIDs.contains(lift.id) {
            if let context = matchingContext(in: workout, lift: lift, requiresExactMatch: false) {
                return context
            }
        }

        var nearestDistance = TimeInterval.greatestFiniteMagnitude
        var nearestContext: RecentPRSetContext?
        for workout in workouts {
            let distance = abs(workout.completedAt.timeIntervalSince(lift.performedAt))
            guard distance <= 172_800, distance < nearestDistance,
                  let context = matchingContext(in: workout, lift: lift, requiresExactMatch: true) else {
                continue
            }
            nearestDistance = distance
            nearestContext = context
        }
        return nearestContext
    }

    private nonisolated static func matchingContext(
        in workout: CompletedWorkout,
        lift: LiftSubmission,
        requiresExactMatch: Bool
    ) -> RecentPRSetContext? {
        let exercises = workout.exercises.filter { exerciseMatchesLift($0, lift: lift) }
        guard !exercises.isEmpty else { return nil }
        let workingSetsByPrescriptionID = Dictionary(
            grouping: workout.sets.lazy.filter { $0.isComplete && !$0.isWarmup },
            by: \.prescriptionID
        )
        let candidates = exercises.flatMap { exercise in
            (workingSetsByPrescriptionID[exercise.id] ?? [])
                .map { RecentPRSetContext(workout: workout, exercise: exercise, set: $0) }
        }
        guard !candidates.isEmpty else { return nil }
        let liftWeightInPounds = MeasurementFormatting.convert(lift.weight, from: lift.unit, to: .pounds)

        if let exact = candidates.first(where: { context in
            context.set.reps == lift.repetitions && abs(setWeightInPounds(context.set) - liftWeightInPounds) < 0.6
        }) {
            return exact
        }
        guard !requiresExactMatch else { return nil }
        return candidates.min { lhs, rhs in
            let lhsDistance = abs(setWeightInPounds(lhs.set) - liftWeightInPounds) + Double(abs((lhs.set.reps ?? 0) - lift.repetitions) * 20)
            let rhsDistance = abs(setWeightInPounds(rhs.set) - liftWeightInPounds) + Double(abs((rhs.set.reps ?? 0) - lift.repetitions) * 20)
            return lhsDistance < rhsDistance
        }
    }

    private nonisolated static func exerciseMatchesLift(_ exercise: WorkoutExerciseSnapshot, lift: LiftSubmission) -> Bool {
        if exercise.exerciseID == lift.exerciseID || exercise.rankingExerciseID == lift.exerciseID { return true }
        let exerciseName = exercise.exerciseName.lowercased().filter(\.isLetter)
        let liftName = lift.exerciseName.lowercased().filter(\.isLetter)
        return exerciseName == liftName
    }

    private nonisolated static func setWeightInPounds(_ set: WorkoutSetLog) -> Double {
        guard let weight = set.weight else { return 0 }
        return MeasurementFormatting.convert(weight, from: set.recordedUnit, to: .pounds)
    }

    private func trackingKind(for exercise: WorkoutExerciseSnapshot) -> ExerciseTrackingKind {
        let catalog = appState.trainingExerciseLibrary.first { $0.id == exercise.exerciseID }
        return ExerciseTrackingKind(catalog?.trackingType ?? "Weight + Reps")
    }
}

struct HomeNotificationCenterView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    private var store: NotificationStore { appState.notificationStore }

    var body: some View {
        let generation = store.readyGeneration
        return NavigationStack {
            AppBackground {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if let message = store.loadError {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(message)
                                Button("Retry") { Task { await store.refreshProductionData() } }
                                    .disabled(store.isRefreshing)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let message = store.markReadError {
                            Text(message)
                                .foregroundStyle(Color.liftRed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if generation == nil {
                            if let message = appState.remotePresentationError {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(message)
                                    Button("Retry account check") { Task { await appState.verifyRemotePresentation() } }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ProgressView("Checking your account")
                            }
                        } else if store.isRefreshing && appState.notifications.isEmpty {
                            ProgressView("Loading notifications")
                        } else if appState.notifications.isEmpty && store.loadError == nil {
                            emptyState
                        } else {
                            ForEach(appState.sortedNotifications) { notification in
                                VStack(alignment: .trailing, spacing: 0) {
                                    Button {
                                        guard store.currentNotification(id: notification.id, generation: generation) != nil else { return }
                                        dismiss()
                                        Task {
                                            await Task.yield()
                                            appState.openNotification(id: notification.id, generation: generation)
                                        }
                                    } label: {
                                        notificationRow(notification)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityValue(notification.isRead ? "Read" : "Unread")
                                    .accessibilityHint(accessibilityHint(for: notification))
                                    if !notification.isRead {
                                        Button {
                                            Task { await store.markRead(notification.id, generation: generation) }
                                        } label: {
                                            Text("Mark as read")
                                                .font(.subheadline.weight(.semibold))
                                                .frame(minHeight: LiftDesign.minimumTouchTarget)
                                                .padding(.horizontal, 12)
                                        }
                                        .accessibilityLabel(notification.kind == "forum_reply" ? "Mark reply as read" : "Mark \(notification.title) as read")
                                        .disabled(store.isMarkingRead)
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                }
                .scrollIndicators(.hidden)
                .refreshable {
                    guard let generation, store.readyGeneration == generation else { return }
                    await store.refreshProductionData()
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
                if appState.unreadNotificationCount > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Mark all as read") {
                            Task { await store.markAllRead(generation: generation) }
                        }
                        .disabled(store.isMarkingRead)
                    }
                }
            }
        }
        .task { await store.refreshProductionData() }
    }

    private func notificationRow(_ notification: NotificationItem) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: symbol(for: notification.kind))
                .font(LiftTypography.cardTitle)
                .foregroundStyle(Color.liftAccentText)
                .frame(width: 44, height: 44)
                .background(tint(for: notification.kind).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(notification.kind == "forum_reply" ? "New reply" : notification.title)
                        .font(.headline)
                        .foregroundStyle(Color.liftText)
                    Spacer()
                    if !notification.isRead {
                        Circle()
                            .fill(Color.liftBlue)
                            .frame(width: 8, height: 8)
                    }
                }
                Text(notification.kind == "forum_reply" ? "Open the discussion to check for replies." : notification.message)
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(LiftTimeFormatter.relativeNoSeconds(from: notification.createdAt))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
            }

            Image(systemName: "chevron.right")
                .font(LiftTypography.compactEmphasis)
                .foregroundStyle(Color.liftAccentText)
                .frame(maxHeight: .infinity)
        }
        .padding(14)
        .background(notification.isRead ? Color.liftCard : Color.liftBlue.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(notification.isRead ? Color.liftSeparator : Color.liftBlue.opacity(0.32), lineWidth: 1)
        }
    }

    private var emptyState: some View {
        LiftEmptyState(
            title: "You’re all caught up",
            message: "Replies, lift reviews and achievements will appear here.",
            symbolName: "bell.slash.fill"
        )
    }

    private func symbol(for kind: String) -> String {
        let value = kind.lowercased()
        if value.contains("approved") { return "checkmark.seal.fill" }
        if value.contains("ranking") { return "chart.line.uptrend.xyaxis" }
        if value.contains("achievement") { return "trophy.fill" }
        if value.contains("friend") { return "person.badge.plus" }
        return "bell.fill"
    }

    private func accessibilityHint(for notification: NotificationItem) -> String {
        let kind = notification.kind.lowercased()
        if kind.contains("ranking") { return "Opens your strength progress" }
        if kind.contains("friend") { return "Opens your profile" }
        if kind.contains("gym") { return "Opens your gym details" }
        if kind.contains("lift") || kind.contains("approved") || kind.contains("rejected") || kind.contains("achievement") {
            return "Opens your profile"
        }
        return "Opens the related area"
    }

    private func tint(for kind: String) -> Color {
        let value = kind.lowercased()
        if value.contains("approved") { return .liftGreen }
        if value.contains("ranking") { return .liftAccentText }
        if value.contains("achievement") { return .liftGold }
        return .liftPurple
    }
}

struct StreakDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let streakWeeks: Int
    let summary: HomeWeeklySummary
    private var trainingDaysThisWeek: Int { summary.completedTrainingDayCount }
    private let weeklyTrainingDayTarget = 3

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(spacing: 16) {
                            Image(systemName: "flame.fill")
                                .font(.largeTitle).foregroundStyle(Color.liftOrange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(streakWeeks == 1 ? "1 week streak" : "\(streakWeeks) week streak")
                                    .font(.title.weight(.bold))
                                Text("Consecutive weeks with 3 training days")
                                    .font(.subheadline).foregroundStyle(Color.liftMuted)
                            }
                        }
                        Text("This week").font(LiftTypography.cardTitle)
                        WeeklyTrainingActivityCard(summary: summary)
                        ProgressView(value: Double(min(trainingDaysThisWeek, weeklyTrainingDayTarget)), total: Double(weeklyTrainingDayTarget))
                            .tint(Color.liftControlTint)
                            .accessibilityLabel("Streak qualification this week")
                        Text(streakMessage).font(.subheadline)
                        Text("Each day with a saved working set counts once. Multiple workouts on the same day do not add extra days. Your streak stays active while this week is still in progress.")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Weekly streak")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) } }
        }
    }

    private var streakMessage: String {
        if trainingDaysThisWeek < weeklyTrainingDayTarget {
            let daysRemaining = weeklyTrainingDayTarget - trainingDaysThisWeek
            if streakWeeks == 0 {
                return "Train on \(daysRemaining) more day\(daysRemaining == 1 ? "" : "s") this week to start a streak."
            }
            return "Train on \(daysRemaining) more day\(daysRemaining == 1 ? "" : "s") this week to keep your streak active."
        }
        return "This week qualifies. Keep training on three different days next week to extend your streak."
    }
}
