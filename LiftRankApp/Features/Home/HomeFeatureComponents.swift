import Charts
import SwiftUI

extension HomeView {
    @ViewBuilder
    var workoutStatus: some View {
        if let active = appState.activeWorkout {
            let workoutIcon = Image(systemName: active.pausedAt == nil ? "dumbbell.fill" : "pause.fill")
                .font(LiftTypography.sectionTitle)
                .foregroundStyle(Color.liftGold)
                .frame(width: 48, height: 48)
                .background(Color.liftGold.opacity(0.14))
                .clipShape(Circle())
            let workoutDetails = VStack(alignment: .leading, spacing: 4) {
                Text("WORKOUT IN PROGRESS")
                    .font(.caption2.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(Color.liftGold)
                Text(active.name)
                    .font(LiftTypography.cardTitle)
                    .foregroundStyle(Color.liftText)
                Text(active.pausedAt == nil ? "Continue logging your sets" : "Paused — ready when you are")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            let resumeAction = HStack(spacing: 8) {
                Text("Resume")
                    .font(LiftTypography.rowEmphasis)
                    .foregroundStyle(Color.liftGold)
                Image(systemName: "arrow.right")
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftGold)
            }
            Button {
                appState.router.cover = .activeWorkout
            } label: {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                workoutIcon
                                workoutDetails
                            }
                            resumeAction
                                .fixedSize(horizontal: true, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        HStack(spacing: 14) {
                            workoutIcon
                            workoutDetails
                            Spacer(minLength: 8)
                            resumeAction
                        }
                    }
                }
                .padding(16)
                .contentShape(Rectangle())
                .liftSurface()
                .overlay {
                    RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous)
                        .stroke(Color.liftGold.opacity(0.35), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Resume active workout, \(active.name)")
            .accessibilityIdentifier("home.activeWorkout.resume")
        }
    }

    @ViewBuilder
    var workoutSyncStatus: some View {
        if appState.isAuthenticated && !appState.isDemoMode {
            let state = appState.workoutSyncStore.historySyncState
            if state != .synced {
                let pendingCount = appState.workoutSyncStore.pendingCompletedWorkoutUploads.count
                let copy: (String, String, String, Color) = switch state {
                case .local:
                    ("Workout saved on this device", "\(pendingCount) workout\(pendingCount == 1 ? "" : "s") waiting to sync when the connection is available.", "arrow.triangle.2.circlepath", .orange)
                case .syncing:
                    ("Syncing workout history", "Keeping this workout available across your devices.", "arrow.triangle.2.circlepath", .liftAccentText)
                case .stale:
                    ("Workout history may be out of date", "Refresh to update your Home stats.", "clock.arrow.circlepath", .orange)
                case .needsAttention:
                    ("Workout sync needs attention", appState.workoutSyncStore.unreadableRemoteWorkoutCount > 0
                     ? "\(appState.workoutSyncStore.unreadableRemoteWorkoutCount) saved workout\(appState.workoutSyncStore.unreadableRemoteWorkoutCount == 1 ? "" : "s") could not load. Retry sync."
                     : "Your workout is saved on this device. Try again when you’re online.", "exclamationmark.triangle.fill", .orange)
                case .synced:
                    ("", "", "", .clear)
                }
                let canRetry = state == .local || state == .stale || state == .needsAttention
                let syncContent = HStack(spacing: 10) {
                    Image(systemName: copy.2)
                        .foregroundStyle(copy.3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copy.0)
                            .font(LiftTypography.rowEmphasis)
                        Text(copy.1)
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    Spacer(minLength: 4)
                    if canRetry {
                        Text(state == .needsAttention ? "Retry sync" : "Sync now")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                }
                if canRetry {
                    Button {
                        Task { await appState.synchronizeCompletedWorkoutHistory(force: true) }
                    } label: {
                        syncContent
                            .padding(12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .homePanelStyle()
                    .accessibilityLabel(state == .needsAttention ? "Retry workout sync" : "Sync workout now")
                    .accessibilityValue(copy.1)
                } else {
                    syncContent
                        .padding(12)
                        .homePanelStyle()
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(copy.0)
                        .accessibilityValue(copy.1)
                }
            }
        }
    }

    @ViewBuilder
    var savedAccountDataStatus: some View {
        if appState.isAuthenticated && !appState.isDemoMode && appState.competitionStore.isProductionDataLoading {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Loading saved lift data")
                        .font(.subheadline.weight(.bold))
                    Text("Your account is still being restored.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Spacer(minLength: 4)
            }
            .padding(12)
            .homePanelStyle()
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    var trainingAlerts: some View {
        let stalledLifts = Array(appState.plateauInsights
            .filter { RankingCalculator.strengthTierExerciseIDs.contains($0.exerciseID) }
            .prefix(2))
        let stalledLiftNames = stalledLifts.map { $0.exerciseName }.joined(separator: ", ")
        let recoveringMuscles = Array(
            appState.recoverySummaries()
                .filter { $0.hoursSinceTraining < 48 }
                .prefix(2)
        )
        let thisWeekVolume = appState.homeWeeklySummary().volume
        let priorWeekVolumes = (1...4).compactMap { offset -> Double? in
            guard let date = Calendar.current.date(byAdding: .weekOfYear, value: -offset, to: .now) else { return nil }
            return appState.homeWeeklySummary(referenceDate: date).volume
        }
        let baselineVolume = priorWeekVolumes.isEmpty ? 0 : priorWeekVolumes.reduce(0, +) / Double(priorWeekVolumes.count)
        let unusualVolume = appState.trainingProgressStore.hasFourFullWeeksOfHistory()
            && baselineVolume > 0 && thisWeekVolume >= baselineVolume * 1.5
        let signalCount = (stalledLifts.isEmpty ? 0 : 1)
            + (recoveringMuscles.isEmpty ? 0 : 1)
            + (unusualVolume ? 1 : 0)
        if signalCount > 0 {
            Button {
                openWeeklyProgress()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Image(systemName: "equal.circle.fill")
                                .foregroundStyle(Color.liftGold)
                            Text(signalCount == 1 ? "Training alert" : "Training alerts")
                                .font(LiftTypography.rowEmphasis)
                            Text("\(signalCount)")
                                .font(LiftTypography.compactEmphasis)
                                .foregroundStyle(Color.liftAccentText)
                        }
                        if !stalledLifts.isEmpty {
                            Text("Possible plateau")
                                .font(LiftTypography.compactEmphasis)
                            Text("\(stalledLiftNames)")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                                .lineLimit(2)
                        }
                        if !recoveringMuscles.isEmpty {
                            Text("Recently trained muscles")
                                .font(LiftTypography.compactEmphasis)
                            Text("\(recoveringMuscles.map { $0.muscle.displayName }.joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                                .lineLimit(2)
                        }
                        if unusualVolume {
                            Text("Unusual volume")
                                .font(LiftTypography.compactEmphasis)
                            Text("Volume is \(Int(((thisWeekVolume - baselineVolume) / baselineVolume * 100).rounded()))% above your prior four-week average")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                                .lineLimit(2)
                        }
                        Text("Open Progress")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .homePanelStyle()
            .accessibilityLabel("Training alerts")
            .accessibilityValue("\(signalCount) signal\(signalCount == 1 ? "" : "s")")
            .accessibilityHint("Opens Progress for details and next actions")
        }
    }

    var header: some View {
        let firstName = appState.currentProfile.displayName.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    appState.selectedTab = 3
                } label: {
                    ProfileAvatar(profile: appState.currentProfile, size: 44)
                        .overlay(Circle().stroke(Color.liftAccentText.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open profile")
                Spacer(minLength: 4)
                headerActions
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.liftMuted)
                let name = Text(firstName ?? "").foregroundColor(.liftAccentText)
                (firstName == nil ? Text("Welcome back") : Text("Welcome back, \(name)"))
                    .font(.title2.weight(.semibold))
                    .tracking(-0.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    var headerActions: some View {
        let streak = appState.workoutStreak()
        return HStack(spacing: 4) {
            if !isFirstWorkout {
                Button {
                    Haptics.light()
                    showingStreak = true
                } label: {
                    statusPill(symbol: "flame.fill", value: "\(streak) wk", tint: .orange)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(streak) week streak details")
                .accessibilityShowsLargeContentViewer {
                    Label("\(streak) week streak", systemImage: "flame.fill")
                }
            }

            NativeIconButton(
                symbolName: "bell.fill",
                accessibilityLabel: "Notifications, \(appState.unreadNotificationCount) unread",
                badge: appState.unreadNotificationCount
            ) {
                showingNotifications = true
            }

            NativeIconButton(symbolName: "gearshape.fill", accessibilityLabel: "Open settings") {
                appState.showingSettings = true
            }
        }
    }

    func statusPill(symbol: String, value: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(value)
                .font(LiftTypography.rowEmphasis)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8)
        .frame(minWidth: 44, minHeight: 44)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.liftCard)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .stroke(Color.liftSeparator, lineWidth: 1)
        }
        .accessibilityLabel("\(value) streak")
    }

    var trainingOverviewCard: some View {
        let today = scheduledWorkoutToday
        let missed = today == nil ? appState.missedScheduledWorkout() : nil
        let todayComplete = today != nil && todayScheduledSessionCompleted
        let programComplete = selectedProgramIsCompleteForHome
        let completed = todayComplete || programComplete
        let unscheduled = !completed && missed == nil && today == nil && !appState.selectedPlanIsFlexible
        let title = homeTrainingTitle(today: today, missed: missed, todayComplete: todayComplete, programComplete: programComplete)
        let subtitle = homeTrainingSubtitle(today: today, missed: missed, todayComplete: todayComplete, programComplete: programComplete)
        let action = completed ? "View Progress" : missed != nil ? "Log missed workout"
            : appState.selectedPlanIsFlexible ? "Choose workout" : unscheduled ? "Start a workout" : "Start workout"

        return Button {
            if todayComplete || programComplete {
                openWeeklyProgress()
            } else if let scheduled = appState.scheduledWorkout(), appState.activeWorkout == nil {
                if appState.startWorkout(scheduled.session) {
                    appState.router.cover = .activeWorkout
                }
            } else {
                appState.requestedTrackerSegment = "Today"
                appState.trainingTrackerStartOnProgress = false
                appState.selectedTab = 2
            }
        } label: {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: completed ? "checkmark" : "dumbbell.fill")
                        .font(.headline)
                        .foregroundStyle(Color.liftOnAccent)
                        .frame(width: 40, height: 40)
                        .background(Color.liftLime, in: Circle())
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(completed ? "TRAINING PROGRESS" : missed != nil ? "MISSED WORKOUT" : "TODAY")
                        .font(.caption2.bold())
                        .tracking(1)
                        .foregroundStyle(Color.liftAccentText)
                    Text(unscheduled ? action : title)
                        .font(.headline.bold())
                        .foregroundStyle(Color.liftText)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                    if !completed, let scheduled = appState.scheduledWorkout() {
                        let prescriptions = appState.prescriptions(for: scheduled.session)
                        Text("\(prescriptions.count) exercises · \(prescriptions.reduce(0) { $0 + $1.sets }) sets")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    if !unscheduled {
                        Text(action)
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.liftAccentText)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right")
                    .font(.body.bold())
                    .foregroundStyle(Color.liftAccentText)
            }
            .padding(16)
            .homePanelStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unscheduled ? action : "\(title), \(action)")
        .accessibilityValue(subtitle)
    }

    private func homeTrainingTitle(
        today: WorkoutDaySummary?,
        missed: (week: WorkoutWeek, session: WorkoutSession, date: Date)?,
        todayComplete: Bool,
        programComplete: Bool
    ) -> String {
        if programComplete { return "Program complete" }
        if todayComplete { return "Completed: \(today?.workout ?? "Today's workout")" }
        if let missed { return "Missed: \(missed.session.name)" }
        if appState.activeWorkout != nil { return "Resume: \(today?.workout ?? "Active workout")" }
        if appState.selectedPlanIsFlexible { return "Choose today’s workout" }
        return todayWorkoutTitle
    }

    private func homeTrainingSubtitle(
        today: WorkoutDaySummary?,
        missed: (week: WorkoutWeek, session: WorkoutSession, date: Date)?,
        todayComplete: Bool,
        programComplete: Bool
    ) -> String {
        if programComplete { return "Ready for your next program." }
        if todayComplete { return "Today's session is saved." }
        if let missed { return missedWorkoutSubtitle(missed) }
        if appState.activeWorkout != nil { return "Workout in progress • Continue logging your sets." }
        if appState.selectedPlanIsFlexible { return "Train any day, in any order. Pick the workout that fits how you feel." }
        return todayWorkoutSubtitle(today)
    }

    private var todayScheduledSessionCompleted: Bool {
        guard let scheduled = appState.scheduledWorkout() else { return false }
        return appState.completedWorkouts.contains {
            $0.sourceSessionID == scheduled.session.id && !$0.completedWorkingSets.isEmpty
        } || appState.isFullyCompletedPlanSession(scheduled.session)
    }

    private var selectedProgramIsCompleteForHome: Bool {
        let sessions = appState.selectedPlanWeeks.flatMap { appState.sessions(for: $0) }
        guard !sessions.isEmpty else { return false }
        return sessions.allSatisfy { session in
            let planned = appState.prescriptions(for: session)
            return !planned.isEmpty && appState.completedPrescriptionCount(for: session) >= planned.count
        }
    }

    var todayWorkoutTitle: String {
        scheduledWorkoutToday?.workout ?? "No workout planned"
    }

    func todayWorkoutSubtitle(_ workout: WorkoutDaySummary?) -> String {
        guard workout != nil else {
            if let next = appState.nextScheduledWorkout() {
                return "Next · \(next.session.name) · \(LiftTimeFormatter.shortDateNoTime(next.date))"
            }
            return "No workout scheduled today"
        }
        let week = appState.currentSelectedProgramWeek?.weekNumber
            ?? appState.selectedPlanWeeks.first?.weekNumber
        let weekLabel = week.map { "Week \($0)" } ?? ""
        return [appState.selectedWorkoutPlan?.name ?? "Workout plan", weekLabel]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    func missedWorkoutSubtitle(_ missed: (week: WorkoutWeek, session: WorkoutSession, date: Date)) -> String {
        let planName = appState.selectedWorkoutPlan?.name ?? "Workout plan"
        let progression = appState.workoutPlanProgressionSettings
            .first { $0.planID == appState.selectedWorkoutPlanID }?.method.rawValue
        let plannedSets = appState.prescriptions(for: missed.session).reduce(0) { $0 + $1.sets }
        let details = [
            "Scheduled \(LiftTimeFormatter.shortDateNoTime(missed.date))",
            "Week \(missed.week.weekNumber)",
            progression,
            "\(plannedSets) planned sets"
        ].compactMap { $0 }.joined(separator: " • ")
        return "\(planName) • \(details)"
    }


    var scheduledWorkoutToday: WorkoutDaySummary? {
        guard let scheduled = appState.scheduledWorkout() else { return nil }
        let prescriptions = appState.prescriptions(for: scheduled.session)
        return WorkoutDaySummary(
            day: scheduled.session.day,
            workout: scheduled.session.name,
            exercises: prescriptions.count,
            completed: appState.completedPrescriptionCount(for: scheduled.session)
        )
    }

    private var trainingVolumeCard: some View {
        let summary = appState.homeWeeklySummary()
        let unit = appState.currentProfile.preferredUnit.shortLabel
        let peak = summary.points.map(\.volume).max() ?? 0
        let latest = summary.points.last { $0.volume > 0 }?.date
        return VStack(alignment: .leading, spacing: 10) {
            (dynamicTypeSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
             : AnyLayout(HStackLayout(spacing: 8))) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Training volume · This week")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.liftMuted)
                    Text("\(summary.volume.formatted(.number.precision(.fractionLength(0)))) \(unit)")
                        .font(.title.bold())
                        .monospacedDigit()
                        .tracking(-0.6)
                        .accessibilityIdentifier("home.weekVolume")
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button { openWeeklyProgress() } label: {
                    HStack(spacing: 4) {
                        Text("View progress")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(Color.liftAccentText)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View progress")
            }
            if peak > 0 && dynamicTypeSize.isAccessibilitySize {
                ForEach(summary.points.filter { $0.count > 0 }) { point in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.date, format: .dateTime.weekday(.wide))
                            .font(.subheadline.bold())
                        Text("\(point.volume.formatted(.number.precision(.fractionLength(0)))) \(unit) · \(point.count) \(point.count == 1 ? "workout" : "workouts")")
                            .font(.subheadline)
                        ProgressView(value: point.volume, total: peak)
                            .tint(Color.liftControlTint)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home.dayVolume")
                }
            } else if peak > 0 {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(summary.points) { point in
                        let isLatest = point.date == latest
                        VStack(spacing: 5) {
                            if point.volume > 0 {
                                Text(point.volume, format: .number.notation(.compactName).precision(.fractionLength(0...1)))
                                    .font(.caption2.bold())
                                    .minimumScaleFactor(0.7)
                                    .lineLimit(1)
                                Capsule()
                                    .fill(Color.liftAccentText.opacity(isLatest ? 1 : 0.85))
                                    .frame(width: 15, height: max(2, 74 * point.volume / peak))
                            } else if point.count > 0 {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.liftAccentText)
                            }
                            Text(point.date, format: .dateTime.weekday(.abbreviated))
                                .font(.caption2.weight(isLatest ? .bold : .medium))
                                .foregroundStyle(isLatest ? Color.liftText : Color.liftMuted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier(point.volume > 0 ? "home.dayVolume" : "home.dayActivity")
                        .accessibilityLabel(Text(point.date, format: .dateTime.weekday(.wide)))
                        .accessibilityValue("\(point.count) \(point.count == 1 ? "workout" : "workouts"), \(point.volume.formatted(.number.precision(.fractionLength(0)))) \(unit)")
                    }
                }
                .background(alignment: .bottom) {
                    VStack {
                        Divider()
                        Spacer()
                        Divider()
                        Spacer()
                        Divider()
                    }
                    .frame(height: 74)
                    .padding(.bottom, 19)
                }
            }
            if peak == 0 {
                WeeklyTrainingActivityCard(summary: summary)
            } else {
                (dynamicTypeSize >= .xxLarge
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                 : AnyLayout(HStackLayout(spacing: 12))) {
                    weeklyStat("Workouts", summary.completedWorkoutCount.formatted(), "dumbbell.fill")
                    weeklyStat("Working sets", summary.completedSetCount.formatted(), "checkmark.circle.fill")
                    weeklyStat("Time", MeasurementFormatting.shortDurationText(summary.duration), "clock.fill")
                }
                .padding(.top, 4)
            }
            Button { showingWeeklyReview = true } label: {
                Label("Weekly review", systemImage: "calendar.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("home.weeklyReview")
        }
        .sheet(isPresented: $showingWeeklyReview) {
            TrainingRecapView(setupFilter: $reviewSetup, period: "Week")
        }
        .padding(.vertical, 4)
    }

    private func weeklyStat(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(Color.liftAccentText)
                    .accessibilityHidden(true)
                Text(value).font(.headline.monospacedDigit())
            }
            Text(title).font(.caption).foregroundStyle(Color.liftMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var activePlan: some View {
        if let plan = appState.selectedWorkoutPlan, let week = appState.currentSelectedProgramWeek {
            let completion = appState.weekCompletion(for: week)
            let percent = completion.formatted(.percent.precision(.fractionLength(0)))
            Button {
                appState.requestedTrackerSegment = "Plans"
                appState.trainingTrackerStartOnProgress = false
                appState.selectedTab = 2
            } label: {
                HStack(spacing: 14) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        ZStack {
                            Circle().stroke(Color.liftOverlay, lineWidth: 5)
                            Circle().trim(from: 0, to: completion)
                                .stroke(Color.liftAccentText, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text(percent).font(.caption.bold()).minimumScaleFactor(0.7).lineLimit(1)
                                .padding(4)
                        }
                        .frame(width: 54, height: 54)
                        .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Active program · Week \(week.weekNumber)")
                            .font(.caption.weight(.semibold)).foregroundStyle(Color.liftMuted)
                        Text(plan.name).font(.headline)
                        Text("\(percent) of planned exercises complete")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.liftMuted)
                }
                .padding(16)
                .homePanelStyle()
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens training programs")
            .accessibilityIdentifier("home.activePlan")
        }
    }

    @ViewBuilder
    private var muscleFocus: some View {
        if let week = appState.weeklyWorkingSetsByMuscle().last, !week.counts.isEmpty {
            let leading = week.counts.keys.filter { $0 != .fullBody && week.counts[$0, default: 0] > 0 }
                .sorted {
                    let a = week.counts[$0, default: 0], b = week.counts[$1, default: 0]
                    return a == b ? $0.displayName < $1.displayName : a > b
                }.prefix(4)
            if let first = leading.first {
                VStack(alignment: .leading, spacing: 8) {
                    dashboardSectionHeader("Muscle focus", actionTitle: "View all") {
                        openWeeklyProgress(.muscle)
                    }
                    Text("Primary working sets this week").font(.caption).foregroundStyle(Color.liftMuted)
                    (dynamicTypeSize >= .xxLarge
                     ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                     : AnyLayout(HStackLayout(spacing: 18))) {
                        WeeklyMuscleMap(week: week)
                            .frame(maxWidth: .infinity)
                        VStack(spacing: 12) {
                            ForEach(leading) { muscle in
                                let count = week.counts[muscle, default: 0]
                                VStack(spacing: 4) {
                                    HStack {
                                        Text(muscle.displayName)
                                        Spacer(minLength: 2)
                                        Text(count.formatted()).monospacedDigit().bold()
                                    }
                                    .font(.caption)
                                    ProgressView(value: Double(count), total: Double(week.counts[first, default: 1]))
                                        .tint(Color.liftControlTint)
                                        .accessibilityHidden(true)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var bodyweightTrend: some View {
        let entries = appState.bodyweightEntries.filter { ($0.actual ?? 0) > 0 && $0.targetDate <= .now }
            .sorted { $0.targetDate < $1.targetDate }.suffix(8)
        if let latest = entries.last, let weight = latest.actual {
            let unit = appState.currentProfile.preferredUnit
            VStack(alignment: .leading, spacing: 8) {
                dashboardSectionHeader("Bodyweight", actionTitle: "Measurements") {
                    openWeeklyProgress(.body)
                }
                Text(MeasurementFormatting.formatBodyweight(weight, preferredUnit: unit))
                    .font(.title2.weight(.semibold).monospacedDigit())
                Text(latest.targetDate, format: .dateTime.month(.abbreviated).day().year())
                    .font(.caption).foregroundStyle(Color.liftMuted)
                if entries.count > 1 {
                    Chart(entries, id: \.id) { entry in
                        if let pounds = entry.actual {
                            let value = MeasurementFormatting.convert(pounds, from: .pounds, to: unit)
                            LineMark(x: .value("Date", entry.targetDate), y: .value(unit.shortLabel, value))
                                .symbol(.circle)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .foregroundStyle(Color.liftAccentText)
                    .frame(height: 116)
                }
            }
        }
    }

    var strengthOverviewCard: some View {
        let awards = appState.achievements
        let unlockedTitles = Set(appState.achievementUnlocks.map(\.title))
        let earnedCount = awards.filter { unlockedTitles.contains($0.title) }.count
        let isLoading = appState.isLoadingInitialTrainingData && earnedCount == 0
        let needsSync = earnedCount == 0 && appState.workoutSyncStore.historySyncState == .needsAttention
        return Button {
            openWeeklyProgress()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "medal.fill")
                    .foregroundStyle(Color.liftGold)
                Text("Awards")
                    .font(LiftTypography.rowEmphasis)
                Spacer()
                if isLoading {
                    ProgressView().accessibilityIdentifier("home.awards.loading")
                } else {
                    Text(needsSync ? "Unavailable" : "\(earnedCount) earned")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftMuted)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .homePanelStyle()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLoading ? "Open awards, loading" : needsSync ? "Open awards, sync unavailable" : "Open awards, \(earnedCount) earned")
    }

    var highlights: some View {
        Button {
            selectedBodyweightEntry = BodyweightEditorPresentation(
                ownerID: appState.currentProfile.id,
                entries: appState.bodyweightEntries,
                currentBodyweightPounds: appState.currentProfile.bodyweightPounds
            )
        } label: {
            Label("Log bodyweight", systemImage: "scalemass.fill")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget, alignment: .leading)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.liftAccentText)
        .accessibilityIdentifier("home.quickAction.bodyweight")
    }


    @ViewBuilder
    var lastWorkout: some View {
        if let workout = appState.completedWorkouts.max(by: { $0.completedAt < $1.completedAt }) {
            let completedExerciseIDs = Set(workout.completedWorkingSets.map(\.prescriptionID))
            let trainedExercises = workout.exercises
                .filter { completedExerciseIDs.contains($0.id) }
            let volume = workout.totalVolume(in: workout.unit, catalog: appState.trainingExerciseLibrary)
            NavigationLink {
                CompletedWorkoutDetailView(workout: workout, isPresentedModally: false)
                    .environmentObject(appState)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("LAST WORKOUT", systemImage: "checkmark.circle.fill")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                        Spacer(minLength: 8)
                        Text(workout.completedAt, format: .dateTime.month(.abbreviated).day())
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                        Image(systemName: "chevron.right")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    Text(workout.name.range(of: #"^Workout \d+$"#, options: .regularExpression) != nil
                         ? appState.workoutSessions.first { $0.id == workout.sourceSessionID }?.name ?? workout.name
                         : workout.name)
                        .font(LiftTypography.sectionTitle)
                        .foregroundStyle(Color.liftText)
                    if workout.name.range(of: #"^Workout \d+$"#, options: .regularExpression) != nil {
                        Text(trainedExercises.prefix(2).map(\.exerciseName).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    Text("\(MeasurementFormatting.shortDurationText(workout.duration)) · \(workout.completedWorkingSets.count) \(workout.completedWorkingSets.count == 1 ? "set" : "sets") · \(trainedExercises.count) \(trainedExercises.count == 1 ? "exercise" : "exercises")")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                    if volume > 0 {
                        Label("\(MeasurementFormatting.displayRecordedVolume(volume, recordedUnit: workout.unit, preferredUnit: appState.currentProfile.preferredUnit).formatted(.number.precision(.fractionLength(0)))) \(appState.currentProfile.preferredUnit.shortLabel) total volume", systemImage: "scalemass")
                            .font(LiftTypography.rowEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .homePanelStyle()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.lastWorkout")
        }
    }

    var recentPRs: some View {
        let recentLifts = Array((appState.canPresentRemoteData ? appState.currentUserLifts : []).sorted {
            if $0.performedAt != $1.performedAt { return $0.performedAt > $1.performedAt }
            return $0.createdAt > $1.createdAt
        }.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            dashboardSectionHeader("Recent lifts", actionTitle: "Submit lift") {
                appState.showingSubmitSheet = true
            }

            Text("Your latest submitted lifts. Open one for details.")
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)

            VStack(spacing: 0) {
                if recentLifts.isEmpty {
                    Button {
                        appState.showingSubmitSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "trophy.fill")
                                .foregroundStyle(Color.liftGold)
                                .frame(width: 38, height: 38)
                                .background(Color.liftGold.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Log your first PR")
                                    .font(LiftTypography.rowEmphasis)
                                    .foregroundStyle(Color.liftText)
                                Text("Submit a lift to start tracking personal records.")
                                    .font(.caption)
                                    .foregroundStyle(Color.liftMuted)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.right")
                                .font(LiftTypography.compactEmphasis)
                                .foregroundStyle(Color.liftAccentText)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.recentPRs.emptyAction")
                } else {
                    ForEach(Array(recentLifts.enumerated()), id: \.element.id) { index, lift in
                        let prAccessibilityLabel = "Open \(lift.exerciseName) PR, \(MeasurementFormatting.formatRecordedWeight(lift.weight, unit: lift.unit)), \(lift.resolvedEvidenceStatus.displayName)"
                        Button {
                            appState.router.sheet = .recentPR(lift)
                        } label: {
                            HStack(alignment: .top, spacing: 13) {
                                Image(systemName: index == 0 ? "trophy.fill" : liftSymbol(for: lift.exerciseName))
                                    .font(LiftTypography.sectionTitle)
                                    .foregroundStyle(Color.liftGold)
                                .frame(width: 42, height: 42)
                                .background(Color.liftGold.opacity(0.11))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                VStack(alignment: .leading, spacing: 3) {
                                    if index == 0 {
                                        Text("LATEST SUBMISSION")
                                            .font(.caption2.weight(.medium))
                                            .tracking(0.8)
                                            .foregroundStyle(Color.liftGold)
                                    }
                                    Text(lift.exerciseName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(Color.liftText)
                                    Text(MeasurementFormatting.recordedLiftSetText(weight: lift.weight, unit: lift.unit, repetitions: lift.repetitions, includeRepLabel: true))
                                        .font(.headline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.liftAccentText)
                                    if lift.visibility == .privateLift {
                                        Label("Private PR", systemImage: "lock.fill")
                                            .font(.caption)
                                            .foregroundStyle(Color.liftMuted)
                                    }
                                    VerificationBadge(evidenceStatus: lift.resolvedEvidenceStatus, compact: true)
                                        .padding(.top, 3)
                                }

                                Spacer(minLength: 8)

                                Image(systemName: "chevron.right")
                                    .font(LiftTypography.compactEmphasis)
                                    .foregroundStyle(Color.liftAccentText)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(prAccessibilityLabel)
                        .accessibilityHint(liftHasVideo(lift) ? "Shows PR video and attempt details" : "Shows the workout set and attempt details")

                        if index < recentLifts.count - 1 {
                            Divider()
                                .overlay(Color.liftSeparator)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .homePanelStyle()
        }
    }

    var closestRivals: some View {
        let rivals = appState.canPresentRemoteData ? appState.suggestedTrainingRivals : []
        return VStack(alignment: .leading, spacing: 12) {
            dashboardSectionHeader("Closest Rivals", actionTitle: "Compete") {
                appState.router.sheet = .compete(.init())
            }
            Text("Find your next training benchmark.")
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)
            if rivals.isEmpty {
                Text("Explore rankings to discover lifters. Public lifts help us find closer matches.")
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .homePanelStyle()
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(rivals, id: \.profile.id) { rival in
                            NavigationLink {
                                ProfileView(profile: rival.profile, surface: .public, showsDismissButton: false)
                            } label: {
                                VStack(spacing: 10) {
                                    ProfileAvatar(profile: rival.profile, size: 64)
                                    Text(rival.profile.displayName)
                                        .font(LiftTypography.rowEmphasis)
                                        .foregroundStyle(Color.liftText)
                                        .lineLimit(2)
                                    Text(rival.reason)
                                        .font(.caption)
                                        .foregroundStyle(Color.liftMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("View profile")
                                        .font(LiftTypography.compactEmphasis)
                                        .foregroundStyle(Color.liftAccentText)
                                        .frame(minHeight: 44)
                                }
                                .multilineTextAlignment(.center)
                                .padding(16)
                                .frame(width: dynamicTypeSize.isAccessibilitySize ? 260 : 180)
                                .homePanelStyle()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .accessibilityIdentifier("home.closestRivals")
            }
        }
    }

    func liftHasVideo(_ lift: LiftSubmission) -> Bool {
        lift.videoAssetID != nil || lift.localVideoURL != nil || lift.remoteVideoURL != nil
    }

    func liftSymbol(for exerciseName: String) -> String {
        let normalized = exerciseName.lowercased()
        if normalized.contains("squat") { return "figure.strengthtraining.functional" }
        if normalized.contains("bench") { return "figure.strengthtraining.traditional" }
        if normalized.contains("deadlift") { return "figure.strengthtraining.functional" }
        if normalized.contains("row") { return "figure.rower" }
        if normalized.contains("pulldown") || normalized.contains("pull-down") || normalized.contains("pullover") { return "figure.climbing" }
        if normalized.contains("curl") { return "figure.stand" }
        if normalized.contains("fly") || normalized.contains("rear delt") { return "figure.stand" }
        if normalized.contains("lateral raise") || normalized.contains("front raise") { return "figure.stand" }
        if normalized.contains("lunge") || normalized.contains("step-up") || normalized.contains("step up") { return "figure.walk" }
        if normalized.contains("calf raise") { return normalized.contains("seated") ? "figure.seated.side" : "figure.stand" }
        if normalized.contains("leg press") { return "figure.seated.side" }
        if normalized.contains("hip thrust") || normalized.contains("glute bridge") { return "figure.strengthtraining.functional" }
        if normalized.contains("shrug") { return "figure.stand" }
        if normalized.contains("overhead press") || normalized.contains("shoulder press") || normalized.contains("push press") || normalized.contains("arnold press") || normalized.contains("military press") {
            return "figure.stand"
        }
        if normalized.contains("push-up") || normalized.contains("push up") || normalized.contains("dip") {
            return "figure.strengthtraining.functional"
        }
        return "figure.strengthtraining.functional"
    }

    func openWeeklyProgress(_ category: TrackerProgressCategory = .consistency) {
        appState.router.progressCategory = category
        appState.trainingTrackerStartOnProgress = true
        appState.requestedTrackerSegment = "Progress"
        appState.selectedTab = 2
    }

    func dashboardSectionHeader(
        _ title: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        CompactSectionHeader(title: title, actionTitle: actionTitle, action: action)
    }
}

struct WeeklyTrainingActivityCard: View {
    let summary: HomeWeeklySummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ForEach(summary.points) { point in
                    VStack(spacing: 5) {
                        Text(point.date, format: .dateTime.weekday(.narrow))
                            .font(.caption)
                        Image(systemName: point.count > 0 ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(point.count > 0 ? Color.liftAccentText : Color.liftMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(point.date.formatted(date: .complete, time: .omitted)): \(point.count) \(point.count == 1 ? "workout" : "workouts")")
                }
            }
            Text("\(summary.completedWorkoutCount) \(summary.completedWorkoutCount == 1 ? "workout" : "workouts") · \(summary.completedSetCount) working \(summary.completedSetCount == 1 ? "set" : "sets") this week")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
        }
    }
}

extension HomeView {
    @ViewBuilder
    var featureBody: some View {
        if isActiveTab {
            homeContent
        } else {
            AppBackground {
                Color.clear
            }
        }
    }

    private var isFirstWorkout: Bool {
        appState.completedWorkouts.isEmpty && appState.currentUserLifts.isEmpty
            && appState.selectedWorkoutPlan == nil && appState.activeWorkout == nil
    }

    private var homeContent: some View {
        AppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    savedAccountDataStatus
                    workoutStatus
                    if isFirstWorkout {
                        LiftCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Start your first workout")
                                    .font(LiftTypography.sectionTitle)
                                Text("Choose a plan for guided sessions, or build a workout as you go.")
                                    .foregroundStyle(Color.liftMuted)
                                PrimaryButton(title: "Choose a plan", symbolName: "list.bullet.clipboard") {
                                    appState.requestedTrackerSegment = "Plans"
                                    appState.trainingTrackerStartOnProgress = false
                                    appState.selectedTab = 2
                                }
                                Button("Build a workout") {
                                    appState.requestedTrackerSegment = "Today"
                                    appState.trainingTrackerStartOnProgress = false
                                    appState.selectedTab = 2
                                }
                                .foregroundStyle(Color.liftAccentText)
                                .frame(minHeight: 44)
                            }
                        }
                    } else {
                        if appState.activeWorkout == nil { trainingOverviewCard }
                        trainingVolumeCard
                    }
                    RivalSeasonView()
                    if !isFirstWorkout {
                        activePlan
                        lastWorkout
                        muscleFocus
                        trainingAlerts
                        recentPRs
                        strengthOverviewCard
                    }
                    workoutSyncStatus
                    bodyweightTrend
                    highlights
                    closestRivals
                }
                .padding(.horizontal, LiftDesign.screenHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 116)
            }
            .scrollIndicators(.hidden)
            .clipped()
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            appState.recordLaunchReadyIfNeeded()
        }
        .sheet(isPresented: $showingNotifications) {
            HomeNotificationCenterView()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingStreak) {
            StreakDetailView(
                streakWeeks: appState.workoutStreak(),
                summary: appState.homeWeeklySummary()
            )
                .presentationDetents([.medium])
        }
        .sheet(item: $selectedBodyweightEntry) { entry in
            BodyweightEntryEditor(presentation: entry)
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showingAwards) {
            NavigationStack {
                AwardsView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Close", systemImage: "xmark") { showingAwards = false }.labelStyle(.iconOnly)
                        }
                    }
            }
                .environmentObject(appState)
        }
    }
}
