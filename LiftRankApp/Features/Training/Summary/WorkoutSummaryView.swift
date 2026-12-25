import PhotosUI
import SwiftUI

struct WorkoutSummaryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let initialSummary: WorkoutSummary
    let onComplete: (Int, String, [UUID: URL], Set<UUID>, Date) -> Bool
    let onDone: () -> Void
    @Binding private var effort: Int
    @Binding private var notes: String
    @Binding private var sharePRs: Bool
    @Binding private var selectedPRSetIDs: Set<UUID>
    @Binding private var selectedVideoItems: [UUID: PhotosPickerItem]
    @Binding private var videoURLsBySetID: [UUID: URL]
    @State private var videoLoadIDs: [UUID: UUID] = [:]
    @State private var videoError: String?
    @State private var hasSavedWorkout = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var celebrated = false
    @State private var savedSummary: WorkoutSummary?
    @State private var savedMilestones: [String] = []
    @State private var savedPRCandidates: [WorkoutPRCandidate] = []
    @State private var savedVolumeRecord: WorkoutPRDetector.VolumeRecord?
    @State private var savedEstimateGains: [WorkoutPRDetector.EstimateGain] = []
    @State private var savedComparison: WorkoutComparison?
    @State private var savedAchievementBadges: [Achievement] = []
    @State private var sharedPRCandidates: [WorkoutPRCandidate] = []
    @State private var savedAchievementProgress: (title: String, progress: Double, status: String)?
    @State private var showsAllAchievements = false
    @State private var showsNotes = false
    @State private var finishedDuration: TimeInterval?
    @State private var finishedUnit: UnitSystem?
    @State private var celebrationUnit: UnitSystem = .pounds

    init(
        summary: WorkoutSummary,
        effort: Binding<Int>,
        notes: Binding<String>,
        sharePRs: Binding<Bool>,
        selectedPRSetIDs: Binding<Set<UUID>>,
        selectedVideoItems: Binding<[UUID: PhotosPickerItem]>,
        videoURLsBySetID: Binding<[UUID: URL]>,
        onDone: @escaping () -> Void,
        onComplete: @escaping (Int, String, [UUID: URL], Set<UUID>, Date) -> Bool
    ) {
        self.initialSummary = summary
        self.onComplete = onComplete
        self.onDone = onDone
        _effort = effort
        _notes = notes
        _sharePRs = sharePRs
        _selectedPRSetIDs = selectedPRSetIDs
        _selectedVideoItems = selectedVideoItems
        _videoURLsBySetID = videoURLsBySetID
    }

    private var summary: WorkoutSummary {
        if hasSavedWorkout { return savedSummary ?? initialSummary }
        return appState.activeWorkoutSummary() ?? initialSummary
    }

    private var savedWorkoutStatus: String {
        guard appState.isAuthenticated && !appState.isDemoMode else { return "Saved on this device" }
        if appState.workoutSyncStore.pendingCompletedWorkoutUploads.contains(where: { $0.id == summary.id }) {
            return "Saved on this device · Waiting to sync"
        }
        switch appState.workoutSyncStore.historySyncState {
        case .synced: return "Saved to your account"
        case .needsAttention: return "Saved on this device · Sync needs attention"
        case .stale: return "Saved on this device · Sync status unavailable"
        case .local: return "Saved on this device · Waiting to sync"
        case .syncing: return "Saved on this device · Sync in progress"
        }
    }

    private var prCandidates: [WorkoutPRCandidate] {
        appState.activeWorkoutPRCandidates()
    }

    private func recordsCompletionDate(at date: Date) -> Date {
        guard let workout = appState.activeWorkout else { return date }
        return workout.historyCompletionDate(at: date) ?? max(date, workout.startedAt)
    }

    private func estimateGains(before completionDate: Date) -> [WorkoutPRDetector.EstimateGain] {
        guard let workout = appState.activeWorkout else { return [] }
        return WorkoutPRDetector.estimateGains(exercises: workout.exercises,
            sets: appState.workoutSetLogs.filter { $0.workoutID == workout.id },
            history: appState.completedWorkouts.filter { $0.completedAt < completionDate },
            excluding: workout.id, catalog: appState.trainingExerciseLibrary)
    }

    @ViewBuilder private func estimateCard(_ gains: [WorkoutPRDetector.EstimateGain]) -> some View {
        if !gains.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("New estimated 1RM", systemImage: "trophy.fill")
                    .font(LiftTypography.cardTitle).foregroundStyle(Color.liftGold)
                ForEach(gains) { gain in
                    VStack(alignment: .leading) {
                        Text(gain.name).font(.subheadline.weight(.semibold))
                        let unit = appState.currentProfile.preferredUnit
                        Text("\(MeasurementFormatting.formatDisplayedWeight(gain.previous, unit: unit)) → \(MeasurementFormatting.formatDisplayedWeight(gain.current, unit: unit))")
                            .font(.subheadline.monospacedDigit())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(Color.liftGold.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func exerciseComparison(_ previous: CompletedWorkout) -> WorkoutComparison {
        WorkoutComparison(exercises: appState.activeWorkout?.exercises ?? [],
            sets: appState.workoutSetLogs.filter { $0.workoutID == appState.activeWorkout?.id },
            previous: previous, catalog: appState.trainingExerciseLibrary)
    }

    @ViewBuilder private func lineupChanges(_ comparison: WorkoutComparison) -> some View {
        if !comparison.added.isEmpty || !comparison.omitted.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Changes since last session").font(LiftTypography.cardTitle)
                if !comparison.added.isEmpty {
                    Label("Added · " + comparison.added.joined(separator: ", "), systemImage: "plus.circle.fill")
                        .foregroundStyle(Color.liftGreen)
                }
                if !comparison.omitted.isEmpty {
                    Label("Left out · " + comparison.omitted.joined(separator: ", "), systemImage: "minus.circle")
                        .foregroundStyle(Color.orange)
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(Color.liftCard, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var activeDuration: TimeInterval {
        appState.activeWorkout?.elapsedDuration() ?? 0
    }

    private var plannedSessionProgress: WorkoutPlanProgress? {
        guard let workout = appState.activeWorkout,
              let session = appState.workoutSessions.first(where: { $0.id == workout.sourceSessionID }) else { return nil }
        let prescriptions = appState.prescriptions(for: session)
        guard !prescriptions.isEmpty else { return nil }
        return WorkoutPlanProgress(prescriptions: prescriptions, exercises: workout.exercises,
                                   sets: appState.workoutSetLogs.filter { $0.workoutID == workout.id })
    }

    private var plannedProgramMilestone: String? {
        guard plannedSessionProgress?.isComplete == true,
              let activeWorkout = appState.activeWorkout,
              let sessionID = activeWorkout.sourceSessionID,
              let session = appState.workoutSessions.first(where: { $0.id == sessionID }),
              let week = appState.workoutWeeks.first(where: { $0.id == session.weekID }),
              let plan = appState.workoutPlans.first(where: { $0.id == week.planID }) else { return nil }
        let planWeekIDs = Set(appState.workoutWeeks.filter { $0.planID == plan.id }.map(\.id))
        let plannedSessionCount = appState.workoutSessions.filter {
            planWeekIDs.contains($0.weekID) && !appState.prescriptions(for: $0).isEmpty
        }.count
        guard plannedSessionCount > 0 else { return nil }
        let priorCompletedSessionIDs = Set(appState.workoutSessions.filter {
            planWeekIDs.contains($0.weekID) && appState.isFullyCompletedPlanSession($0)
        }.map(\.id))
        guard !priorCompletedSessionIDs.contains(sessionID) else { return nil }
        let priorCompletedCount = priorCompletedSessionIDs.count
        let completedCount = priorCompletedCount + 1
        if completedCount >= plannedSessionCount { return "Program complete: \(plan.name)" }
        if completedCount == 1 { return "First planned session complete" }
        let halfway = max(2, Int(ceil(Double(plannedSessionCount) / 2)))
        return completedCount == halfway ? "Halfway through \(plan.name)" : nil
    }

    private var previousComparableWorkout: CompletedWorkout? {
        appState.previousComparableWorkout(for: summary)
    }

    static func projectedWorkoutStreak(
        completedWorkouts: [CompletedWorkout],
        completingAt: Date,
        calendar: Calendar = .current
    ) -> Int {
        WorkoutHistoryCalendarData.workoutStreaks(
            completedWorkoutDates: completedWorkouts
                .filter { !$0.completedWorkingSets.isEmpty }
                .map(\.completedAt) + [completingAt],
            referenceDate: completingAt,
            calendar: calendar
        ).current
    }

    private func nextAchievementProgress() -> (title: String, progress: Double, status: String)? {
        let stats = appState.competitiveStatistics
        let unlockedTitles = Set(appState.achievementUnlocks.map(\.title))
        let current = [
            (suffix: " Workouts", current: Double(stats.totalWorkouts), unit: "workouts"),
            (suffix: " Reps", current: Double(stats.totalWorkingSetRepetitions), unit: "reps"),
            (suffix: " Training Hours", current: stats.totalActiveTrainingTime / 3600, unit: "hrs"),
            (suffix: " kg Lifted Volume", current: stats.lifetimeWorkingSetVolume, unit: "")
        ]

        return appState.achievements.compactMap { achievement in
            guard !unlockedTitles.contains(achievement.title) else { return nil }
            for item in current where achievement.title.hasSuffix(item.suffix) {
                let prefix = String(achievement.title.dropLast(item.suffix.count))
                    .replacingOccurrences(of: ",", with: "")
                guard let target = Double(prefix), target > 0 else { continue }
                let progress = min(1, max(0, item.current / target))
                guard progress > 0, progress < 1 else { continue }
                let status: String
                if item.suffix == " kg Lifted Volume" {
                    status = MeasurementFormatting.awardWeightProgress(currentKilograms: item.current, targetKilograms: target, unit: appState.currentProfile.preferredUnit)
                } else if item.unit == "hrs" {
                    status = MeasurementFormatting.awardMetricProgress(current: item.current, target: target, unit: "hrs")
                } else {
                    status = "\(Int(item.current)) / \(Int(target)) \(item.unit)"
                }
                return (title: MeasurementFormatting.awardDisplay(for: achievement, unit: celebrationUnit).title,
                        progress: progress, status: status)
            }
            return nil
        }
        .max { $0.progress < $1.progress }
    }

    static func newlyUnlockedTitles(
        projected: [String],
        alreadyEarned: Set<String>
    ) -> [String] {
        projected.filter { !alreadyEarned.contains($0) }
    }

    var body: some View {
        let activeDuration = activeDuration
        let summaryUnit = appState.activeWorkout?.unit ?? appState.currentProfile.preferredUnit

        NavigationStack {
            AppBackground {
                if hasSavedWorkout {
                    savedWorkoutContent
                } else {
                    ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(summary.workoutName)
                                .font(LiftTypography.cardTitle)
                            Text((appState.activeWorkout?.startedAt ?? .now).formatted(date: .abbreviated, time: .omitted))
                                .font(.subheadline)
                                .foregroundStyle(Color.liftMuted)
                            Text("\(summary.completedExercises)/\(summary.totalExercises) exercises with logged work · \(summary.totalSets) working \(summary.totalSets == 1 ? "set" : "sets") · \(durationText(activeDuration))")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Total volume: \(formattedVolume(summary.totalVolume, unit: summaryUnit))")
                                .font(.headline.weight(.bold).monospacedDigit())
                            if let plannedSessionProgress {
                                Text("Plan reference").font(.caption.weight(.semibold))
                                Label(
                                    plannedSessionProgress.isComplete ? "All planned sets logged" : "Some planned sets are missing",
                                    systemImage: plannedSessionProgress.isComplete ? "checkmark.circle" : "minus.circle"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(plannedSessionProgress.isComplete ? Color.liftGreen : Color.liftGold)
                                Text("\(plannedSessionProgress.matchedSets) of \(plannedSessionProgress.plannedSets) planned sets logged · \(plannedSessionProgress.extraSets) extra sets")
                                    .font(.caption)
                                    .foregroundStyle(Color.liftMuted)
                                ForEach(plannedSessionProgress.unmetTargets, id: \.self) { target in
                                    Text(target).font(.caption).foregroundStyle(Color.liftMuted)
                                }
                            }
                            if let workout = appState.activeWorkout {
                                let unknownMachines = workout.exercises.filter { exercise in
                                    exercise.machineLoadType == nil &&
                                    MachineLoadType.applies(to: exercise.equipment, trackingType: exercise.trackingType ?? "Weight + Reps") &&
                                    appState.setLogs(for: exercise).contains(where: \.isComplete)
                                }
                                if !unknownMachines.isEmpty {
                                    Text("Setup not recorded: \(unknownMachines.map(\.exerciseName).joined(separator: ", ")). Choose a setup in Review exercises & sets, or save with setup not recorded.")
                                        .font(.caption).foregroundStyle(Color.liftGold)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.liftCard)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        Label(appState.isDemoMode ? "Demo mode · save to this demo profile" : "Save to your private workout history", systemImage: appState.isDemoMode ? "testtube.2" : "lock.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.liftMuted)
                        if !prCandidates.isEmpty {
                            Text("Only the PRs you choose below are submitted publicly.")
                                .font(.caption2)
                                .foregroundStyle(Color.liftMuted)
                        }

                        estimateCard(estimateGains(before: recordsCompletionDate(at: .now)))
                        exerciseReviewSection
                        if !prCandidates.isEmpty { prSubmissionSection }

                        if let previous = previousComparableWorkout {
                            let comparison = exerciseComparison(previous)
                            lineupChanges(comparison)
                            comparisonSection(previous, comparison: comparison)
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            Text("Workout effort · Optional")
                                .font(LiftTypography.sectionTitle)
                            effortSelector
                        }

                        DisclosureGroup("Add a note · Optional", isExpanded: $showsNotes) {
                            TextEditor(text: $notes)
                                .frame(minHeight: 90)
                                .padding(10)
                                .scrollContentBackground(.hidden)
                                .background(Color.liftCard)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(alignment: .topLeading) {
                                    if notes.isEmpty {
                                        Text("Anything to remember for next time?")
                                            .font(.subheadline)
                                            .foregroundStyle(Color.liftMuted)
                                            .padding(.horizontal, 15)
                                            .padding(.vertical, 18)
                                            .allowsHitTesting(false)
                                    }
                                }
                        }

                    }
                    .padding(18)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom) {
                        PrimaryButton(title: "Save & finish", symbolName: "checkmark.circle.fill") {
                            saveWorkout()
                        }
                        .accessibilityIdentifier("workout.finish.save")
                        .disabled(!videoLoadIDs.isEmpty || appState.activeWorkoutFinishReadiness == .empty)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial)
                    }
                }
            }
            .alert("Workout not saved", isPresented: Binding(
                get: { appState.workoutCompletionError != nil },
                set: { if !$0 { appState.workoutCompletionError = nil } }
            )) {
                Button("OK", role: .cancel) { appState.workoutCompletionError = nil }
            } message: {
                Text(appState.workoutCompletionError ?? "Your workout draft is still available. Try saving again.")
            }
            .onDisappear { videoLoadIDs.removeAll() }
            .interactiveDismissDisabled(!videoLoadIDs.isEmpty)
            .navigationTitle(hasSavedWorkout ? "Workout saved" : "Review workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasSavedWorkout {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark", action: onDone).labelStyle(.iconOnly)
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back to workout", systemImage: "chevron.left") { dismiss() }
                            .labelStyle(.iconOnly)
                            .disabled(!videoLoadIDs.isEmpty)
                    }
                }
            }

        }
    }

    private func saveWorkout() {
        let saveDate = Date.now
        let completionDate = recordsCompletionDate(at: saveDate)
        let reviewedSummary = summary
        let workout = appState.activeWorkout
        let recordedUnit = workout?.unit ?? appState.currentProfile.preferredUnit
        let displayUnit = appState.currentProfile.preferredUnit
        let reviewedDuration = workout?.elapsedDuration(at: saveDate) ?? 0
        let workingSets = currentWorkoutWorkingSets
        let reviewedPRCandidates = appState.activeWorkoutPRCandidates(at: saveDate)
        let volumeRecord = WorkoutPRDetector.volumeRecord(
            workingSets: workingSets,
            history: appState.completedWorkouts,
            excluding: reviewedSummary.id,
            before: completionDate,
            catalog: appState.trainingExerciseLibrary
        )
        let gains = estimateGains(before: completionDate)
        let comparison = previousComparableWorkout.map(exerciseComparison)
        let programMilestone = plannedProgramMilestone
            ?? (plannedSessionProgress?.isComplete == true ? "Planned program session complete" : nil)
        let previousStrengthTiers = appState.strengthTierSummary

        let eligibleIDs = Set(reviewedPRCandidates.map(\.setID))
        let sharedIDs = sharePRs ? selectedPRSetIDs.intersection(eligibleIDs) : []
        let previouslyUnlocked = Set(appState.achievementUnlocks.map(\.title))
        guard onComplete(effort, notes, videoURLsBySetID.filter { sharedIDs.contains($0.key) }, sharedIDs, saveDate) else { return }

        let earnedNow = Set(Self.newlyUnlockedTitles(
            projected: appState.achievementUnlocks.map(\.title),
            alreadyEarned: previouslyUnlocked
        ))
        let advancedLifts = appState.strengthTierSummary.advancedLifts(comparedTo: previousStrengthTiers)
        savedSummary = reviewedSummary
        savedPRCandidates = reviewedPRCandidates
        savedVolumeRecord = volumeRecord
        savedEstimateGains = gains
        savedComparison = comparison
        savedMilestones = [programMilestone].compactMap { $0 }
            + advancedLifts.map { "\($0.exerciseName) reached \($0.currentTier.label)" }
        savedAchievementBadges = appState.achievements.filter { earnedNow.contains($0.title) }
        sharedPRCandidates = reviewedPRCandidates.filter { sharedIDs.contains($0.setID) }
        finishedDuration = reviewedDuration
        finishedUnit = recordedUnit
        celebrationUnit = displayUnit
        savedAchievementProgress = nextAchievementProgress()
        hasSavedWorkout = true
    }

    private var savedWorkoutContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                celebrationHero
                savedSummaryMetrics
                personalRecords
                earnedAwards
                if !savedMilestones.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        celebrationHeading("Milestones")
                        ForEach(savedMilestones.indices, id: \.self) { index in
                            celebrationRow(savedMilestones[index], symbol: "flag.checkered", accent: .liftPurple)
                        }
                    }
                }
                if !sharedPRCandidates.isEmpty {
                    prSharingStatus
                }
                if let workout = appState.completedWorkouts.first(where: { $0.id == summary.id }) {
                    DisclosureGroup("Training details") {
                        VStack(alignment: .leading, spacing: 12) {
                            if let savedComparison { lineupChanges(savedComparison) }
                            WorkoutTrainingResultView(workout: workout)
                        }
                        .padding(.top, 8)
                    }
                    .font(LiftTypography.rowEmphasis)
                    .tint(Color.liftAccentText)
                    .padding(14)
                    .liftSurface()
                }
                savedAchievementAndProgramContent
            }
            .padding(18)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "Done", symbolName: "checkmark", action: onDone)
                .accessibilityIdentifier("workout.finish.saved.done")
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
        }
    }

    private var celebrationHero: some View {
        VStack(spacing: 8) {
            HStack(spacing: 20) {
                Image(systemName: "sparkle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.liftPurple)
                    .offset(y: 8)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 48, weight: .semibold))
                    .foregroundStyle(Color.liftGreen)
                    .frame(width: 76, height: 76)
                    .background(Color.liftGreen.opacity(0.12), in: Circle())
                    .overlay(Circle().strokeBorder(Color.liftGreen.opacity(0.24)))
                    .scaleEffect(celebrated || reduceMotion ? 1 : 0.78)
                    .onAppear {
                        guard !celebrated else { return }
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.36)) { celebrated = true }
                    }
                    .sensoryFeedback(.success, trigger: celebrated)
                Image(systemName: "sparkles")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.liftGold)
                    .offset(y: -9)
            }
            .accessibilityHidden(true)
            Text("Workout saved")
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(summary.workoutName)
                .font(.headline)
            Text(savedWorkoutStatus)
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(Color.liftCard)
                .overlay {
                    RoundedRectangle(cornerRadius: 24).fill(
                        LinearGradient(
                            colors: [.liftPurple.opacity(0.20), .liftGreen.opacity(0.14), .liftGold.opacity(0.16)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.liftPurple.opacity(0.24)))
    }

    @ViewBuilder private var personalRecords: some View {
        if !savedPRCandidates.isEmpty || !savedEstimateGains.isEmpty || savedVolumeRecord != nil {
            VStack(alignment: .leading, spacing: 8) {
                celebrationHeading("Personal records")
                ForEach(savedPRCandidates) { candidate in
                    celebrationRow(
                        candidate.exerciseName,
                        category: Self.loggedRecordTitle(candidate),
                        detail: MeasurementFormatting.recordedLiftSetText(
                            weight: candidate.weight, unit: candidate.unit,
                            repetitions: candidate.repetitions, includeRepLabel: true
                        ),
                        symbol: candidate.repetitions == 1 ? "trophy.fill" : "dumbbell.fill",
                        accent: .liftGreen
                    )
                }
                ForEach(savedEstimateGains) { gain in
                    celebrationRow(
                        gain.name, category: "Estimated 1RM improvement",
                        detail: recordProgress(previous: gain.previous, current: gain.current),
                        symbol: "chart.line.uptrend.xyaxis", accent: .liftPurple
                    )
                }
                if let record = savedVolumeRecord {
                    celebrationRow(
                        "Workout volume PR",
                        detail: recordProgress(previous: record.previousKilograms, current: record.currentKilograms),
                        categoryDetail: "Weight × reps across weighted working sets",
                        symbol: "bolt.fill", accent: .liftRed
                    )
                }
            }
            .accessibilityIdentifier("workout.finish.saved.records")
        }
    }

    @ViewBuilder private var earnedAwards: some View {
        if !savedAchievementBadges.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                celebrationHeading("Awards unlocked")
                ForEach(savedAchievementBadges) { achievement in
                    let displayed = MeasurementFormatting.awardDisplay(for: achievement, unit: celebrationUnit)
                    celebrationRow(displayed.title, symbol: displayed.symbolName, accent: .liftGold)
                }
            }
            .accessibilityIdentifier("workout.finish.saved.awards")
        }
    }

    private func celebrationHeading(_ title: String) -> some View {
        Text(title)
            .font(LiftTypography.sectionTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private func celebrationRow(
        _ title: String, category: String? = nil, detail: String? = nil, categoryDetail: String? = nil,
        symbol: String, accent: Color
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let category {
                    Text(category)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.subheadline.monospacedDigit())
                }
                if let categoryDetail {
                    Text(categoryDetail)
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(0.22)))
    }

    static func loggedRecordTitle(_ candidate: WorkoutPRCandidate) -> String {
        if candidate.repetitions == 1 {
            return candidate.previousBestKilograms == nil ? "First logged 1-rep best" : "Logged 1-rep PR"
        }
        return candidate.previousBestKilograms == nil
            ? "First recorded \(candidate.repetitions)-rep best"
            : "\(candidate.repetitions)-rep PR"
    }

    private func recordProgress(previous: Double, current: Double) -> String {
        func formatted(_ kilograms: Double) -> String {
            MeasurementFormatting.formatDisplayedWeight(kilograms, unit: celebrationUnit) {
                $0.formatted(.number.precision(.fractionLength(0...2)))
            }
        }
        return "\(formatted(previous)) → \(formatted(current))"
    }

    @ViewBuilder private var savedAchievementAndProgramContent: some View {
            if let savedAchievementProgress {
                achievementProgressCard(savedAchievementProgress)
            }

            Button {
                showsAllAchievements.toggle()
            } label: {
                Label(
                    showsAllAchievements ? "Hide achievements" : "View all achievements",
                    systemImage: showsAllAchievements ? "chevron.up" : "chevron.down"
                )
                .font(LiftTypography.rowEmphasis)
                .foregroundStyle(Color.liftAccentText)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workout.finish.saved.achievements")

            if showsAllAchievements {
                VStack(alignment: .leading, spacing: 10) {
                    Text("All achievements")
                        .font(LiftTypography.cardTitle)
                    ForEach(appState.achievements) { achievement in
                        let isUnlocked = appState.achievementUnlocks.contains { $0.title == achievement.title }
                        Label(MeasurementFormatting.awardDisplay(for: achievement, unit: celebrationUnit).title,
                              systemImage: isUnlocked ? achievement.symbolName : "lock.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isUnlocked ? Color.liftGold : Color.liftMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .background(Color.liftCard)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if appState.selectedPlanIsFlexible {
                Text("Choose any remaining workout whenever you’re ready to train again.")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
            } else if appState.selectedPlanQueueEnabled,
               let session = appState.nextQueuedWorkoutSession,
               let week = appState.selectedPlanWeeks.first(where: { $0.id == session.weekID }) {
                Text("Next: \(session.name) · Week \(week.weekNumber)")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
            } else if let today = appState.scheduledWorkout(), !appState.isCompletedPlanSession(today.session) {
                Text("Still scheduled today: \(today.session.name)")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
            } else if let next = appState.nextScheduledWorkout() {
                Text("Next: \(next.session.name) · \(LiftTimeFormatter.shortDateNoTime(next.date))")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
            }
    }

    private func achievementProgressCard(
        _ progress: (title: String, progress: Double, status: String)
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Next achievement", systemImage: "sparkles")
                .font(LiftTypography.cardTitle)
                .foregroundStyle(Color.liftAccentText)
            Text(progress.title)
                .font(.subheadline.weight(.semibold))
            ProgressView(value: progress.progress)
                .tint(Color.liftAccentText)
            Text(progress.status)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.liftMuted)
        }
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var prSubmissionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Share these PRs publicly", isOn: $sharePRs)
                .font(LiftTypography.rowEmphasis)
                .tint(Color.liftAccentText)
            Text(sharePRs ? "\(selectedPRSetIDs.intersection(Set(prCandidates.map(\.setID))).count) selected · PRs appear on your profile and eligible rankings after submission. Friends can see new top lifts in Feed when sharing is enabled. Your full workout stays private. An attached video does not mean the lift has been reviewed." : "No PRs will be published from this workout.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            if sharePRs {
                Text("Proof videos can be up to 50 MB and 30 seconds.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }

            let groupedRecords = Dictionary(grouping: prCandidates, by: \.rankingExerciseID)
            ForEach(groupedRecords.keys.sorted(), id: \.self) { exerciseID in
                let records = (groupedRecords[exerciseID] ?? []).sorted { $0.repetitions < $1.repetitions }
                VStack(alignment: .leading, spacing: 10) {
                    Text(records.first?.exerciseName ?? exerciseID)
                        .font(LiftTypography.cardTitle)
                    ForEach(records) { candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(MeasurementFormatting.recordedLiftSetText(weight: candidate.weight, unit: candidate.unit, repetitions: candidate.repetitions))
                                        .font(.headline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(Color.liftGold)
                                    Text(candidate.previousBestKilograms == nil ? "First recorded \(candidate.repetitions)-rep best" : "New \(candidate.repetitions)-rep best")
                                        .font(.caption)
                                        .foregroundStyle(Color.liftMuted)
                                }
                                Spacer()
                                if sharePRs {
                                    Button {
                                        if !selectedPRSetIDs.insert(candidate.setID).inserted {
                                            selectedPRSetIDs.remove(candidate.setID)
                                        }
                                    } label: {
                                        Image(systemName: selectedPRSetIDs.contains(candidate.setID) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(Color.liftAccentText)
                                            .frame(minWidth: 44, minHeight: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Share \(candidate.exerciseName), \(candidate.repetitions)-rep record")
                                    .accessibilityValue(selectedPRSetIDs.contains(candidate.setID) ? "Selected" : "Not selected")
                                }
                            }
                            if sharePRs && selectedPRSetIDs.contains(candidate.setID) {
                                PhotosPicker(
                                    selection: Binding(
                                        get: { selectedVideoItems[candidate.setID] },
                                        set: { item in
                                            selectedVideoItems[candidate.setID] = item
                                            guard let item else { return }
                                            loadVideo(item, for: candidate)
                                        }
                                    ),
                                    matching: .videos
                                ) {
                                    HStack {
                                        if videoLoadIDs[candidate.setID] != nil {
                                            ProgressView()
                                        } else {
                                            Image(systemName: videoURLsBySetID[candidate.setID] == nil ? "video.badge.plus" : "checkmark.circle.fill")
                                        }
                                        Text(videoURLsBySetID[candidate.setID] == nil ? "Attach lift video" : "Video attached")
                                        Spacer()
                                        if videoURLsBySetID[candidate.setID] != nil && videoLoadIDs[candidate.setID] == nil {
                                            Text("Ready")
                                                .foregroundStyle(Color.liftGreen)
                                        }
                                    }
                                    .font(LiftTypography.rowEmphasis)
                                    .foregroundStyle(Color.liftAccentText)
                                    .frame(minHeight: 44)
                                }
                                .disabled(videoLoadIDs[candidate.setID] != nil)
                                .accessibilityHint("Choose a video up to 50 MB and 30 seconds.")
                            }
                        }
                        if candidate.id != records.last?.id { Divider() }
                    }
                }
                .padding(12)
                .background(Color.liftScrim)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let videoError {
                Label(videoError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftRed)
            }
        }
        .padding(14)
        .background(Color.liftGold.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.liftGold.opacity(0.25), lineWidth: 1)
        }
    }

    private func comparisonSection(_ previous: CompletedWorkout, comparison: WorkoutComparison) -> some View {
        let currentUnit = appState.activeWorkout?.unit ?? appState.currentProfile.preferredUnit
        let displayUnit = appState.currentProfile.preferredUnit
        let previousVolume = MeasurementFormatting.displayRecordedVolume(
            previous.totalVolume(in: previous.unit, catalog: appState.trainingExerciseLibrary),
            recordedUnit: previous.unit,
            preferredUnit: displayUnit
        )
        let currentVolume = MeasurementFormatting.displayRecordedVolume(
            summary.totalVolume,
            recordedUnit: currentUnit,
            preferredUnit: displayUnit
        )
        let previousSets = previous.completedWorkingSets.count
        let volumeDelta = currentVolume - previousVolume
        let setDelta = summary.totalSets - previousSets
        let durationDelta = activeDuration - previous.duration
        return DisclosureGroup("View comparison") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Last \(previous.name) · \(previous.completedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline.weight(.semibold))
                Text("Session totals; more volume or time does not necessarily mean better performance.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                LabeledContent("Session volume change (all work)", value: "\(signedValue(volumeDelta)) \(displayUnit.shortLabel)")
                LabeledContent("Working set change", value: signedValue(Double(setDelta)))
                LabeledContent("Duration", value: "\(durationText(abs(durationDelta))) \(durationDelta >= 0 ? "longer" : "shorter")")
                Text("Previous: \(formattedVolume(previousVolume, unit: displayUnit)) in \(previousSets) sets")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                WorkoutComparisonDetailsView(comparison: comparison, unit: displayUnit)
            }
        }
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func durationText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        if seconds >= 3_600 { return "\(seconds / 3_600)h \((seconds % 3_600) / 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }

    private func signedValue(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded >= 0 ? "+\(rounded.formatted())" : rounded.formatted()
    }

    private func formattedVolume(_ value: Double, unit: UnitSystem) -> String {
        "\(Int(value.rounded()).formatted()) \(unit.shortLabel)"
    }

    private var exerciseReviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review exercises & sets").font(LiftTypography.cardTitle)
            VStack(alignment: .leading, spacing: 12) {
                Text("Tap an exercise to review or edit its sets.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                ForEach((appState.activeWorkout?.exercises ?? []).sorted { $0.order < $1.order }) { exercise in
                    let catalog = appState.trainingExerciseLibrary.first(where: { $0.id == exercise.exerciseID })
                        ?? exercise.fallbackCatalogExercise
                    NavigationLink {
                        PrescriptionTrackView(exercise: exercise, catalogExercise: catalog)
                            .environmentObject(appState)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(exercise.exerciseName)
                                .font(LiftTypography.rowEmphasis)
                            if let machineLoadType = exercise.machineLoadType {
                                Text(machineLoadType.rawValue).font(.caption).foregroundStyle(Color.liftMuted)
                            }
                            let progress = appState.activeWorkoutExerciseProgress(for: exercise)
                            Text("\(progress.completedWorkingSets)/\(progress.plannedWorkingSets) working sets")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                            ForEach(appState.setLogs(for: exercise).filter(\.isComplete)) { set in
                                Text("Set \(set.setNumber): \(MeasurementFormatting.workoutSetText(set: set, trackingKind: ExerciseTrackingKind(catalog.trackingType), preferredUnit: appState.currentProfile.preferredUnit, format: MeasurementFormatting.workoutLoadText))\(set.rpe.map { " · RPE \($0)" } ?? "")")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.liftMuted)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.semibold))
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var currentWorkoutWorkingSets: [WorkoutSetLog] {
        Self.achievementWorkingSets(
            workout: appState.activeWorkout,
            logs: appState.workoutSetLogs,
            catalog: appState.trainingExerciseLibrary
        )
    }

    static func achievementWorkingSets(
        workout: ActiveWorkoutState?,
        logs: [WorkoutSetLog],
        catalog: [TrainingExerciseCatalogItem]
    ) -> [WorkoutSetLog] {
        guard let workout else { return [] }
        let exercisesByID = Dictionary(uniqueKeysWithValues: workout.exercises.map { ($0.id, $0) })
        let trackingTypesByExerciseID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0.trackingType) })

        return logs.filter { log in
            guard log.workoutID == workout.id,
                  log.isComplete,
                  !log.isWarmup,
                  let exercise = exercisesByID[log.prescriptionID] else {
                return false
            }
            let rawTrackingType = exercise.trackingType ??
                trackingTypesByExerciseID[exercise.exerciseID]
            return ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps") == .weightReps
        }
    }

    private func loadVideo(_ item: PhotosPickerItem, for candidate: WorkoutPRCandidate) {
        let setID = candidate.setID
        let ownerID = appState.currentProfile.id
        let workoutID = appState.activeWorkout?.id
        let loadID = UUID()
        videoLoadIDs[setID] = loadID
        videoError = nil
        Task { @MainActor in
            @MainActor func isCurrentSelection() -> Bool {
                appState.currentProfile.id == ownerID && appState.activeWorkout?.id == workoutID
                    && workoutID != nil && !hasSavedWorkout && sharePRs && selectedPRSetIDs.contains(setID)
                    && videoLoadIDs[setID] == loadID && selectedVideoItems[setID] == item
            }
            defer {
                if videoLoadIDs[setID] == loadID { videoLoadIDs.removeValue(forKey: setID) }
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadUnknown)
                }
                guard isCurrentSelection() else { return }
                try LiftVideoPolicy.validateFileSize(data.count)
                let fileExtension = item.supportedContentTypes.first?.preferredFilenameExtension ?? "mov"
                let url = try await appState.persistWorkoutVideo(data, fileExtension: fileExtension)
                var accepted = false
                defer {
                    if !accepted { try? FileManager.default.removeItem(at: url) }
                }
                try await LiftVideoPolicy.validateDuration(of: url)
                guard isCurrentSelection() else { return }
                videoURLsBySetID[setID] = url
                accepted = true
            } catch {
                guard isCurrentSelection() else { return }
                selectedVideoItems.removeValue(forKey: setID)
                videoError = (error as? LiftVideoPolicyError)?.errorDescription
                    ?? "That video could not be prepared. Choose it again before saving."
            }
        }
    }

    private func effortLabel(_ value: Int) -> String {
        ["Easy", "Light", "Solid", "Hard", "Max"][value - 1]
    }

    @ViewBuilder
    private var effortSelector: some View {
        if dynamicTypeSize.isAccessibilitySize {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(1...5, id: \.self) { value in effortButton(value) }
            }
        } else {
            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { value in effortButton(value) }
            }
        }
    }

    private func effortButton(_ value: Int) -> some View {
        Button {
            effort = effort == value ? 0 : value
            Haptics.light()
        } label: {
            VStack(spacing: 5) {
                Text("\(value)")
                    .font(LiftTypography.cardTitle)
                Text(effortLabel(value))
                    .font(LiftTypography.compactEmphasis)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(effort == value ? Color.liftBlue : Color.liftCard)
            .foregroundStyle(effort == value ? Color.liftOnAccent : Color.liftMuted)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(value) of 5, \(effortLabel(value))")
        .accessibilityAddTraits(effort == value ? .isSelected : [])
    }

    private func summaryMetric(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(LiftTypography.compactEmphasis)
                .foregroundStyle(Color.liftAccentText)
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.liftMuted)
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var prSharingStatus: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PR sharing")
                .font(LiftTypography.cardTitle)
            Text("Your workout is saved privately. Each selected PR is submitted separately for ranking review.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            ForEach(sharedPRCandidates) { candidate in
                let submission = appState.pendingWorkoutPRSubmissions.first {
                    $0.candidate.completedWorkoutID == candidate.completedWorkoutID && $0.candidate.setID == candidate.setID
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.exerciseName)
                            .font(.subheadline.weight(.semibold))
                        Text(MeasurementFormatting.recordedLiftSetText(weight: candidate.weight, unit: candidate.unit, repetitions: candidate.repetitions))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.liftMuted)
                    }
                    Spacer(minLength: 8)
                    Text(prSharingStatusText(for: submission))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(submission?.state == .failed ? Color.liftRed : Color.liftMuted)
                        .multilineTextAlignment(.trailing)
                }
                if candidate.id != sharedPRCandidates.last?.id { Divider() }
            }
            if sharedPRCandidates.contains(where: { candidate in
                appState.pendingWorkoutPRSubmissions.contains {
                    $0.candidate.setID == candidate.setID && $0.canRetry
                }
            }) {
                Button("Retry PR submissions") {
                    Task { await appState.retryFailedWorkoutPRSubmissions() }
                }
                .font(LiftTypography.rowEmphasis)
                .foregroundStyle(Color.liftAccentText)
                .frame(minHeight: 44)
            }
            NavigationLink {
                ProfileView(profile: appState.currentProfile, surface: .personal, initialSection: .submissions)
            } label: {
                Label("Review lift submissions", systemImage: "arrow.up.right")
                    .font(LiftTypography.rowEmphasis)
                    .foregroundStyle(Color.liftAccentText)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func prSharingStatusText(for submission: PendingWorkoutPRSubmission?) -> String {
        switch submission?.state {
        case .pending, nil: return "Waiting to submit"
        case .uploading: return "Submitting"
        case .failed: return "Failed to submit"
        case .submitted: return "Submitted · Check review status"
        }
    }

    @ViewBuilder
    private var savedSummaryMetrics: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                summaryMetric("Sets", "\(summary.totalSets)", "checkmark.circle.fill")
                summaryMetric("Volume", formattedVolume(summary.totalVolume, unit: finishedUnit ?? appState.currentProfile.preferredUnit), "scalemass.fill")
                summaryMetric("Duration", durationText(finishedDuration ?? activeDuration), "timer")
            }
        } else {
            HStack(spacing: 10) {
                summaryMetric("Sets", "\(summary.totalSets)", "checkmark.circle.fill")
                summaryMetric("Volume", formattedVolume(summary.totalVolume, unit: finishedUnit ?? appState.currentProfile.preferredUnit), "scalemass.fill")
                summaryMetric("Duration", durationText(finishedDuration ?? activeDuration), "timer")
            }
        }
    }

    private func trackingKind(for set: WorkoutSetLog) -> ExerciseTrackingKind {
        guard let exercise = appState.activeWorkout?.exercises.first(where: { $0.id == set.prescriptionID }) else {
            return .weightReps
        }
        let rawTrackingType = exercise.trackingType ??
            appState.trainingExerciseLibrary.first(where: { $0.id == exercise.exerciseID })?.trackingType
        return ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps")
    }
}

struct WorkoutComparisonDetailsView: View {
    let comparison: WorkoutComparison
    let unit: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(comparison.matchedCount) of \(comparison.entries.count) exercises compared")
                .font(.subheadline.weight(.semibold))
            Text("Only matching exercises and recorded setups are compared. Added, missing, or substituted work changes session totals.")
                .font(.caption).foregroundStyle(Color.liftMuted)
            ForEach(comparison.entries) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name + (entry.setup.map { " · \($0)" } ?? ""))
                        .font(.subheadline.weight(.semibold))
                    if let reason = entry.exclusionReason {
                        Text("Not compared: \(reason) \(entry.currentSets) sets logged.")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    } else if let prior = entry.previousVolumeKilograms {
                        Text("\(volume(prior)) → \(volume(entry.currentVolumeKilograms)) · \(entry.previousSets) → \(entry.currentSets) sets")
                            .font(.caption.monospacedDigit()).foregroundStyle(Color.liftMuted)
                    }
                }
            }
            if !comparison.previousOnly.isEmpty {
                Text("Previous work not repeated with the same setup: \(comparison.previousOnly.joined(separator: "; "))")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private func volume(_ kilograms: Double) -> String {
        let value = MeasurementFormatting.convert(kilograms, from: .kilograms, to: unit)
        return "\(Int(value.rounded()).formatted()) \(unit.shortLabel) × reps"
    }
}
