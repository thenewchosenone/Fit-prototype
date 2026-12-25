import Charts
import SwiftUI
import UniformTypeIdentifiers

enum TrackerProgressCategory: String, CaseIterable, Identifiable {
    case consistency = "Consistency"
    case strength = "Strength"
    case muscle = "Muscle"
    case body = "Body"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .consistency: "Progress"
        case .strength: "Exercise progress"
        case .muscle: "Muscle workload"
        case .body: "Body measurements"
        }
    }
}

extension TrainingFocus {
    var startingCategory: TrackerProgressCategory {
        switch self {
        case .bodybuilding: .muscle
        case .powerlifting: .strength
        case .generalFitness, .mixed: .consistency
        }
    }
}

extension TrainingTrackerView {
    var progress: some View {
        return VStack(alignment: .leading, spacing: 18) {
            progressSyncStatus
            if selectedProgressCategory == .consistency {
                Picker("Overview period", selection: $progressOverviewDays) {
                    Text("1M").tag(30)
                    Text("3M").tag(90)
                    Text("1Y").tag(365)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("tracker.progress.overviewPeriod")
                TrainingAnalyticsView(overviewDays: progressOverviewDays)
                RivalStrengthTrend(days: progressOverviewDays)
                recentExerciseProgress
                muscleWorkloadPreview
                bodyweightPreview
                Button("View training recap") { showingTrainingRecap = true }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    .accessibilityIdentifier("tracker.progress.recaps")
                NavigationLink {
                    AppBackground {
                        ScrollView {
                            workoutHistorySection(presentation: appState.workoutHistoryPresentation(
                                displayedMonth: workoutHistoryMonth, selectedDate: selectedWorkoutHistoryDate
                            ))
                            .padding(16)
                        }
                    }
                    .navigationTitle("Workout history")
                    .toolbar(.visible, for: .navigationBar)
                } label: {
                    Label("Workout history", systemImage: "calendar")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("tracker.progress.history")

            }

            if selectedProgressCategory == .strength {
                exerciseProgressSection(options: exerciseTrendOptions)
                    .id("tracker-strength-exercise")
            }

            if selectedProgressCategory == .muscle {
                muscleProgress
            }

            if selectedProgressCategory == .body {
                bodyProgressSection
                WaistMeasurementsSection()
            }
        }
        .sheet(isPresented: $showingProgressPinPicker) {
            ProgressExercisePickerSheet(options: exerciseTrendOptions.filter { !pinnedProgressIDs.contains($0.id) }, selectedID: nil, title: "Pin an exercise") { id in
                setProgressPinned(id, pinned: true)
                showingProgressPinPicker = false
            }
        }
        .sheet(isPresented: $showingTrainingRecap) {
            TrainingRecapView(setupFilter: $progressSetupFilter).environmentObject(appState)
        }
        .sheet(isPresented: $showingStrengthGoalEditor) { strengthGoalEditor }
        .alert("About exercise progress", isPresented: $showingProgressExplanation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Progress compares working-set sequences on the first and latest training days in the selected range. Similar effort means recorded RPE is within one point for each paired set. Estimated 1RM uses working sets of 1–10 reps. Warm-ups and recovery workouts are excluded.")
        }
        .onAppear {
            if !didOpenProgress {
                selectedProgressCategory = .consistency
                didOpenProgress = true
            }
            if let category = appState.router.progressCategory {
                if category == .muscle { selectedVolumeWeek = nil }
                selectedProgressCategory = category
                appState.router.progressCategory = nil
            }
            if selectedProgressCategory == .strength { syncProgressExerciseSelection() }
            if selectedProgressCategory == .consistency { syncWorkoutHistorySelection() }
            Task {
                await appState.synchronizeCompletedWorkoutHistory(force: false)
                await refreshStrengthGoalTargets()
            }
        }
        .onChange(of: appState.completedWorkoutsRevision) {
            if selectedProgressCategory == .strength { syncProgressExerciseSelection() }
            if selectedProgressCategory == .consistency { syncWorkoutHistorySelection() }
        }
        .onChange(of: appState.router.progressCategory) { _, requested in
            if let requested {
                if requested == .muscle { selectedVolumeWeek = nil }
                selectedProgressCategory = requested
                appState.router.progressCategory = nil
            }
        }
        .onChange(of: selectedProgressCategory) { _, category in
            if category == .strength { syncProgressExerciseSelection() }
            if category == .consistency { syncWorkoutHistorySelection() }
        }
        .onChange(of: appState.currentProfile.id) {
            selectedProgressCategory = .consistency
        }
        .onChange(of: selectedProgressExerciseID) { _, exerciseID in
            storedProgressExerciseID = exerciseID ?? ""
        }
        .onChange(of: progressSetupFilter) {
            selectedExerciseStrengthTrendDate = nil
            selectedExerciseWeightTrendDate = nil
        }
    }

    @ViewBuilder
    private var progressSyncStatus: some View {
        if appState.isAuthenticated && !appState.isDemoMode {
            let state = appState.workoutSyncStore.historySyncState
            if state != .synced {
                let pendingCount = appState.workoutSyncStore.pendingCompletedWorkoutUploads.count
                let copy: (String, String, String, Color) = switch state {
                case .local:
                    ("Progress uses history saved on this device", "\(pendingCount) workout\(pendingCount == 1 ? "" : "s") saved on this device; sync when you’re online.", "iphone.and.arrow.forward", .orange)
                case .syncing:
                    ("Refreshing workout history", "Keep this screen open while Progress updates.", "arrow.triangle.2.circlepath", .liftAccentText)
                case .stale:
                    ("Progress may be out of date", "Refresh to update your Progress stats.", "clock.arrow.circlepath", .orange)
                case .needsAttention:
                    ("Progress may be incomplete", appState.workoutSyncStore.unreadableRemoteWorkoutCount > 0
                     ? "\(appState.workoutSyncStore.unreadableRemoteWorkoutCount) saved workout\(appState.workoutSyncStore.unreadableRemoteWorkoutCount == 1 ? "" : "s") could not load. Retry to update Progress."
                     : "Workout history could not refresh. Retry to update Progress.", "exclamationmark.triangle.fill", .orange)
                case .synced:
                    ("", "", "", .clear)
                }
                let canRetry = state == .local || state == .stale || state == .needsAttention
                let content = HStack(spacing: 10) {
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
                        Text("Retry")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                }
                if canRetry {
                    Button {
                        Task { await appState.synchronizeCompletedWorkoutHistory(force: true) }
                    } label: {
                        content
                            .padding(12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(Color.liftCard)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.liftOverlay, lineWidth: 1)
                    }
                    .accessibilityLabel("Retry Progress history refresh")
                    .accessibilityValue(copy.1)
                } else {
                    content
                        .padding(12)
                        .background(Color.liftCard)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.liftOverlay, lineWidth: 1)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(copy.0)
                        .accessibilityValue(copy.1)
                }
            }
        }
    }

    private var comparisonPlans: [WorkoutPlan] {
        appState.workoutPlans.filter { plan in
            appState.workoutPlanProgressionSettings.contains { $0.planID == plan.id }
        }.sorted { $0.name < $1.name }
    }

    private var comparisonPlan: WorkoutPlan? {
        comparisonPlans.first { $0.id.uuidString == progressComparisonPlanID }
            ?? comparisonPlans.first { $0.id == appState.selectedWorkoutPlanID }
            ?? comparisonPlans.first
    }

    private var overviewPerformances: [String: [ExerciseWorkoutPerformance]] {
        let calendar = Calendar.current
        switch progressComparisonScope {
        case "Since date":
            return appState.trainingProgressStore.exercisePerformances(since: calendar.startOfDay(for: progressComparisonStart), setupFilter: progressSetupFilter)
        case "Program":
            guard let plan = comparisonPlan,
                  let start = appState.workoutPlanProgressionSettings.first(where: { $0.planID == plan.id })?.startedAt else { return [:] }
            return appState.trainingProgressStore.exercisePerformances(since: calendar.startOfDay(for: start), planID: plan.id, sessionIDs: comparisonSessionIDs, setupFilter: progressSetupFilter)
        default:
            let start = calendar.date(byAdding: .day, value: 1 - progressOverviewDays, to: calendar.startOfDay(for: .now)) ?? .now
            return appState.trainingProgressStore.exercisePerformances(since: start, setupFilter: progressSetupFilter)
        }
    }

    private func comparisonRangeTitle(_ scope: String) -> String {
        switch scope {
        case "Since date": "Since date"
        case "Program": "Since program start"
        default: "Selected period"
        }
    }

    private var comparisonSessions: [WorkoutSession] {
        guard let plan = comparisonPlan else { return [] }
        let store = appState.programStore
        return store.weeks(planID: plan.id).flatMap { store.sessions(week: $0) }
    }

    private var comparisonSessionIDs: Set<UUID>? {
        guard progressComparisonScope == "Program", let name = progressComparisonSessionName else { return nil }
        return Set(comparisonSessions.filter { $0.name == name }.map(\.id))
    }

    private var recentExerciseProgress: some View {
        let performances = overviewPerformances.mapValues { $0.filter { !$0.completedSets.isEmpty } }
        let pinnedIDs = pinnedProgressIDs
        let recentIDs = appState.trainingProgressStore.recentExerciseIDs(limit: exerciseTrendOptions.count)
        let programExerciseIDs: Set<String>? = progressComparisonScope == "Program" ? comparisonPlan.map { _ in
            let store = appState.programStore
            return Set(comparisonSessions.filter { progressComparisonSessionName == nil || $0.name == progressComparisonSessionName }
                .flatMap { store.prescriptions(session: $0) }.map(\.exerciseID))
        } : nil
        let options = exerciseTrendOptions.filter {
            if let programExerciseIDs { return programExerciseIDs.contains($0.id) }
            return pinnedIDs.contains($0.id) || performances[$0.id, default: []].periodComparison != nil
        }
        let ordered = options.sorted {
            let firstPinned = pinnedIDs.contains($0.id)
            let secondPinned = pinnedIDs.contains($1.id)
            if firstPinned != secondPinned { return firstPinned }
            return (recentIDs.firstIndex(of: $0.id) ?? Int.max) < (recentIDs.firstIndex(of: $1.id) ?? Int.max)
        }
        let previewCount = max(3, ordered.filter { pinnedIDs.contains($0.id) }.count)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Priority exercises").font(LiftTypography.cardTitle)
                Spacer(minLength: 0)
                Button { showingProgressExplanation = true } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44)
                }.accessibilityLabel("About exercise progress")
                Button { showingProgressPinPicker = true } label: {
                    Image(systemName: "pin.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Pin an exercise to Progress")
            }
            let comparisonRangeOptions = ["Period", "Since date"] + (comparisonPlans.isEmpty ? [] : ["Program"])
            ProgressFilterPicker(title: "Comparison range", value: comparisonRangeTitle(progressComparisonScope), selection: $progressComparisonScope) {
                ForEach(comparisonRangeOptions, id: \.self) { option in
                    Text(comparisonRangeTitle(option)).tag(option)
                }
            }
            .accessibilityIdentifier("tracker.progress.comparisonRange")
            ProgressMachineSetupPicker(selection: $progressSetupFilter)
            if progressComparisonScope == "Since date" {
                DatePicker("Starting date", selection: $progressComparisonStart, in: ...Date.now, displayedComponents: .date)
            } else if progressComparisonScope == "Program", let plan = comparisonPlan {
                ProgressFilterPicker(title: "Program", value: plan.name, selection: Binding(
                    get: { comparisonPlan?.id.uuidString ?? "" },
                    set: { progressComparisonPlanID = $0 }
                )) {
                    ForEach(comparisonPlans) { plan in Text(plan.name).tag(plan.id.uuidString) }
                }
                .onChange(of: comparisonPlan?.id) { progressComparisonSessionName = nil }
                ProgressFilterPicker(title: "Program day", value: progressComparisonSessionName ?? "All days", selection: $progressComparisonSessionName) {
                    Text("All days").tag(String?.none)
                    ForEach(Array(Set(comparisonSessions.map(\.name))).sorted(), id: \.self) { name in
                        Text(name).tag(Optional(name))
                    }
                }
                .accessibilityIdentifier("tracker.progress.programDay")
                if let start = appState.workoutPlanProgressionSettings.first(where: { $0.planID == plan.id })?.startedAt {
                    Text("Since \(start.formatted(date: .abbreviated, time: .omitted)) · First to latest training day in this program")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                }
                Text("Only exercises from the selected program days are shown. Each needs working sets on two different dates to show a change.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if options.isEmpty {
                Text(programExerciseIDs != nil ? "No comparable exercises in this program." : "Pin an exercise or log working sets on two different days to see a comparison.").foregroundStyle(Color.liftMuted)
            }
            LazyVGrid(columns: [GridItem(.flexible())], spacing: 0) {
                ForEach(Array(ordered.prefix(showAllProgressComparisons ? ordered.count : previewCount))) { exercise in
                    Button {
                        selectedProgressExerciseID = exercise.id
                        selectedStrengthTrendPeriod = progressComparisonScope == "Period" ? (progressOverviewDays == 30 ? "1M" : progressOverviewDays == 90 ? "3M" : "1Y") : "Comparison"
                        selectedExerciseStrengthTrendDate = nil
                        selectedExerciseWeightTrendDate = nil
                        selectedProgressCategory = .strength
                    } label: {
                        ExerciseScreenerTile(
                            exercise: exercise, performances: performances[exercise.id, default: []],
                            unit: appState.currentProfile.preferredUnit, isPinned: pinnedIDs.contains(exercise.id)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tracker.progress.recentExercise.\(exercise.id)")
                    .contextMenu {
                        Button(pinnedIDs.contains(exercise.id) ? "Unpin exercise" : "Pin exercise") {
                            setProgressPinned(exercise.id, pinned: !pinnedIDs.contains(exercise.id))
                        }
                    }
                }
            }
            if ordered.count > previewCount {
                Button {
                    showAllProgressComparisons.toggle()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(showAllProgressComparisons ? "Show fewer exercises" : "Show all \(ordered.count) exercises",
                              systemImage: showAllProgressComparisons ? "chevron.up" : "chevron.down")
                        Text("Showing \(showAllProgressComparisons ? ordered.count : previewCount) of \(ordered.count)")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("tracker.progress.showAllComparisons")
            }
            Button("Browse exercise details") {
                selectedStrengthTrendPeriod = progressComparisonScope == "Period" ? (progressOverviewDays == 30 ? "1M" : progressOverviewDays == 90 ? "3M" : "1Y") : "Comparison"
                selectedProgressCategory = .strength
            }.frame(minHeight: 44).accessibilityIdentifier("tracker.progress.category.strength")
        }
    }

    private var pinnedProgressIDs: [String] {
        let values = (try? JSONDecoder().decode([String: [String]].self, from: Data(storedPinnedProgressExercises.utf8))) ?? [:]
        return values[appState.currentProfile.id.uuidString] ?? []
    }

    private func setProgressPinned(_ id: String, pinned: Bool) {
        var values = (try? JSONDecoder().decode([String: [String]].self, from: Data(storedPinnedProgressExercises.utf8))) ?? [:]
        var ids = pinnedProgressIDs.filter { $0 != id }
        if pinned { ids.append(id) }
        values[appState.currentProfile.id.uuidString] = ids
        if let data = try? JSONEncoder().encode(values), let encoded = String(data: data, encoding: .utf8) {
            storedPinnedProgressExercises = encoded
        }
    }

    private var muscleWorkloadPreview: some View {
        let weeks = appState.trainingProgressStore.weeklyWorkingSetsByMuscle()
        let completed = Array(weeks.dropLast().suffix(2))
        let current = weeks.last
        let planned = current.map {
            appState.plannedMuscleWorkload(in: DateInterval(start: $0.weekStart, end: $0.weekEnd))
        } ?? [:]
        return LiftCard {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    selectedVolumeWeek = nil
                    selectedProgressCategory = .muscle
                } label: {
                    HStack { Text("Muscle workload").font(LiftTypography.cardTitle); Spacer(); Image(systemName: "chevron.right") }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("tracker.progress.category.muscle")
                if !planned.isEmpty {
                    Text("This week · \(appState.selectedWorkoutPlan?.name ?? "Scheduled plan")")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                    PlannedMuscleWorkloadRows(workload: planned, secondary: current?.secondaryCounts ?? [:], limit: 3)
                } else if completed.count == 2, let before = completed.first, let latest = completed.last, before.hasFullHistory, latest.hasFullHistory {
                    Text("Primary sets · \(before.weekStart.formatted(.dateTime.month(.abbreviated).day())) → \(latest.weekStart.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                    ForEach(Set(latest.counts.keys).union(before.counts.keys).sorted { $0.displayName < $1.displayName }) { muscle in
                        HStack {
                            Text(muscle.displayName)
                            Spacer()
                            Text("\(before.counts[muscle, default: 0]) → \(latest.counts[muscle, default: 0]) sets").monospacedDigit()
                        }.font(.subheadline)
                    }
                } else {
                    Text("No sets scheduled this week. Open muscle workload to review logged sets.")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                }
            }
        }
    }

    private var bodyweightPreview: some View {
        let start = Calendar.current.date(byAdding: .day, value: 1 - progressOverviewDays, to: Calendar.current.startOfDay(for: .now))!
        let entries = appState.bodyweightEntries.filter { ($0.actual ?? 0) > 0 && $0.targetDate >= start && $0.targetDate <= .now }.sorted { $0.targetDate < $1.targetDate }
        return LiftCard {
            VStack(alignment: .leading, spacing: 10) {
                Button { selectedBodyProgressPeriod = progressOverviewDays == 30 ? "1M" : progressOverviewDays == 90 ? "3M" : "1Y"; selectedProgressCategory = .body } label: {
                    HStack { Text("Body measurements").font(LiftTypography.cardTitle); Spacer(); Image(systemName: "chevron.right") }
                }.frame(minHeight: 44)
                .accessibilityIdentifier("tracker.progress.category.body")
                Text("Last \(progressOverviewDays) days · \(entries.count) measurements").font(.caption).foregroundStyle(Color.liftMuted)
                if let first = entries.first, let latest = entries.last, let firstValue = first.actual, let latestValue = latest.actual {
                    Text("\(MeasurementFormatting.formatBodyweight(latestValue, preferredUnit: appState.currentProfile.preferredUnit)) · \(latest.targetDate.formatted(date: .abbreviated, time: .omitted))")
                    if entries.count > 1 {
                        let change = MeasurementFormatting.convert(latestValue - firstValue, from: .pounds, to: appState.currentProfile.preferredUnit)
                        Text("\(change.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) \(appState.currentProfile.preferredUnit.shortLabel) since \(first.targetDate.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                        Chart(entries, id: \.id) { entry in
                            LineMark(x: .value("Date", entry.targetDate), y: .value("Bodyweight", MeasurementFormatting.convert(entry.actual!, from: .pounds, to: appState.currentProfile.preferredUnit)))
                        }.foregroundStyle(Color.liftAccentText).chartYScale(domain: .automatic(includesZero: false)).frame(height: 90)
                    } else {
                        Text("Add another measurement to see a trend.").font(.caption).foregroundStyle(Color.liftMuted)
                    }
                } else {
                    Text("No bodyweight measurements in this period.").font(.caption).foregroundStyle(Color.liftMuted)
                }
            }
        }
    }

    private var bodyProgressSection: some View {
        let entries = appState.bodyweightEntries
            .filter { ($0.actual ?? 0) > 0 && $0.targetDate <= .now }
            .sorted { $0.targetDate < $1.targetDate }
        let dayLimit = ["1M": 30, "3M": 90, "1Y": 365][selectedBodyProgressPeriod]
        let cutoff = dayLimit.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: .now) } ?? .distantPast
        let history = entries.filter { $0.targetDate >= cutoff }
        let unit = appState.currentProfile.preferredUnit
        return VStack(alignment: .leading, spacing: 18) {
            (dynamicTypeSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
             : AnyLayout(HStackLayout(spacing: 12))) {
                Text("Bodyweight trend")
                    .font(LiftTypography.cardTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    selectedBodyweightEntry = BodyweightEditorPresentation(
                        ownerID: appState.currentProfile.id,
                        entries: appState.bodyweightEntries,
                        currentBodyweightPounds: appState.currentProfile.bodyweightPounds
                    )
                } label: {
                    Label("Log", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                .foregroundStyle(Color.liftAccentText)
                .accessibilityLabel("Log bodyweight")
            }
            VStack(alignment: .leading, spacing: 4) {
                if let latest = history.last, let value = latest.actual {
                    Text(MeasurementFormatting.formatBodyweight(value, preferredUnit: unit))
                        .font(.largeTitle.weight(.bold).monospacedDigit())
                    Text("Latest · \(latest.targetDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                } else {
                    Text(entries.isEmpty
                         ? "Log your first dated measurement to start your trend."
                         : "No measurements in this period. Choose a wider range or log a measurement.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
            }
            Picker("Bodyweight period", selection: $selectedBodyProgressPeriod) {
                Text("1M").tag("1M")
                Text("3M").tag("3M")
                Text("1Y").tag("1Y")
                Text("All").tag("All")
            }
            .pickerStyle(.segmented)
            if history.count > 1 {
                Chart(history, id: \.id) { entry in
                    if let value = entry.actual {
                        LineMark(
                            x: .value("Date", entry.targetDate),
                            y: .value("Bodyweight", MeasurementFormatting.convert(value, from: .pounds, to: unit))
                        )
                        .foregroundStyle(Color.liftAccentText)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        PointMark(
                            x: .value("Date", entry.targetDate),
                            y: .value("Bodyweight", MeasurementFormatting.convert(value, from: .pounds, to: unit))
                        )
                        .foregroundStyle(Color.liftAccentText)
                        .symbolSize(24)
                    }
                }
                .chartYAxisLabel(unit.shortLabel, position: .trailing)
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                            .foregroundStyle(Color.liftMuted.opacity(0.25))
                        AxisValueLabel().foregroundStyle(Color.liftMuted)
                    }
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel().foregroundStyle(Color.liftMuted) } }
                .accessibilityRepresentation {
                    VStack(alignment: .leading) {
                        ForEach(history, id: \.id) { entry in
                            if let value = entry.actual {
                                Text("\(entry.targetDate.formatted(date: .abbreviated, time: .omitted)), bodyweight \(MeasurementFormatting.formatBodyweight(value, preferredUnit: unit))")
                            }
                        }
                    }
                }
                .frame(height: 200)
            } else if let onlyEntry = history.first {
                Text("One measurement in this period (\(onlyEntry.targetDate.formatted(date: .abbreviated, time: .omitted))). Add another to see a trend.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
        }
        .padding(18)
        .liftSurface(radius: 20)
    }

    var trainingRecencySection: some View {
        let summaries = Array(appState.recoverySummaries().prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recently trained muscles")
                    .font(LiftTypography.cardTitle)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.liftMuted)
            }

            if summaries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Complete working sets to see when each muscle was last trained.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) { segment = .today }
                    } label: {
                        Label("Start a workout", systemImage: "play.fill")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ForEach(summaries, id: \.muscle) { summary in
                    Button {
                        focusedWorkoutSetID = nil
                        selectedCompletedWorkout = mostRecentWorkout(for: summary.muscle)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock")
                                .foregroundStyle(Color.liftMuted)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.muscle.displayName)
                                    .font(LiftTypography.compactEmphasis)
                                Text("\(summary.setCount) working sets · \(recoveryAgeText(summary.hoursSinceTraining))")
                                    .font(.caption2)
                                    .foregroundStyle(Color.liftMuted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.liftAccentText)
                        }
                        .foregroundStyle(Color.liftText)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .disabled(mostRecentWorkout(for: summary.muscle) == nil)
                    .accessibilityLabel("\(summary.muscle.displayName), \(summary.setCount) working sets, \(recoveryAgeText(summary.hoursSinceTraining))")
                    .accessibilityHint("Opens the most recent workout for this muscle")
                }
                DisclosureGroup("How to read training recency") {
                    Text("Dates describe logged primary work. Time since a workout does not measure recovery or readiness.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                        .padding(.top, 4)
                }
                .font(.caption.weight(.semibold))
                .tint(Color.liftAccentText)
            }
        }
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.liftOverlay, lineWidth: 1)
        }
    }

    private func recoveryAgeText(_ hours: Int) -> String {
        if hours < 1 { return "trained just now" }
        if hours < 24 { return "trained \(hours)h ago" }
        let days = hours / 24
        return "trained \(days)d ago"
    }

    private func strengthGoalOverview(exercise: TrainingExerciseCatalogItem, latestEstimate: ExerciseProgressPoint?) -> some View {
        let target = strengthGoalTargetsKilograms[exercise.id]
        let unit = appState.currentProfile.preferredUnit
        let latest = latestEstimate.map(ExerciseProgressSeries.estimatedOneRepMax)
        return VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Text("Estimated 1RM goal").font(LiftTypography.rowEmphasis)
                Spacer()
                Button(target == nil ? "Add goal" : "Edit goal") {
                    strengthGoalExerciseID = exercise.id
                    loadStrengthGoalTargetDraft()
                    showingStrengthGoalEditor = true
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
            }
            if let strengthGoalError {
                Text(strengthGoalError).foregroundStyle(Color.liftRed)
                Button("Retry goal sync") { Task { await refreshStrengthGoalTargets() } }
                    .frame(minHeight: 44)
            }
            if let target {
                Text("Target \(MeasurementFormatting.formatDisplayedWeight(target, unit: unit))")
                    .font(.headline.monospacedDigit())
                if let latest, let latestEstimate {
                    Text("Latest in this period: \(MeasurementFormatting.formatDisplayedWeight(latest, unit: unit)) · \(latestEstimate.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                    ProgressView(value: min(1, max(0, latest / target)))
                        .tint(Color.liftAccentText)
                        .accessibilityLabel("Estimated 1RM goal progress")
                } else {
                    Text("No eligible estimate in this period.").font(.caption).foregroundStyle(Color.liftMuted)
                }
            } else {
                Text("Set a personal target for \(exercise.name).")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private func mostRecentWorkout(for muscle: ExerciseMuscleRegion) -> CompletedWorkout? {
        appState.trainingHistoryWorkouts.filter { workout in
            workout.exercises.contains { exercise in
                let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                    name: exercise.exerciseName,
                    bodyPart: exercise.bodyPart
                )
                guard profile.primary.contains(where: { $0.trainingSummaryRegion == muscle }) else { return false }
                return workout.sets.contains {
                    $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup
                }
            }
        }.max { $0.completedAt < $1.completedAt }
    }

    private func workoutHistorySection(presentation: WorkoutHistoryCalendarPresentation) -> some View {
        WorkoutHistoryCalendar(
            presentation: presentation,
            unit: appState.currentProfile.preferredUnit,
            displayedMonth: $workoutHistoryMonth,
            selectedDate: $selectedWorkoutHistoryDate
        ) { workout in
            focusedWorkoutSetID = nil
            selectedCompletedWorkout = workout
        } onLogWorkout: { date in
            workoutDateToLog = date
            showingWorkoutDatePicker = true
        }
    }

    private var strengthGoalEditor: some View {
        NavigationStack {
            if let exercise = progressExerciseOptions.first(where: { $0.id == strengthGoalExerciseID }) {
                let estimate = ExerciseProgressSeries.dailyHighestEstimatedOneRepMax(
                    from: appState.trainingProgressStore.exerciseProgressPoints(
                        for: exercise.id, preferredUnit: appState.currentProfile.preferredUnit,
                        setupFilter: MachineLoadType.applies(to: exercise.equipment, trackingType: exercise.trackingType) ? progressSetupFilter : .all
                    )
                ).last.map(ExerciseProgressSeries.estimatedOneRepMax)
                ScrollViewReader { goalScroll in
                    Form {
                        Section("Exercise") {
                            Text(exercise.name)
                                .font(.headline)
                            if let estimate {
                                LabeledContent("Latest estimated 1RM", value: MeasurementFormatting.formatDisplayedWeight(estimate, unit: appState.currentProfile.preferredUnit))
                            } else {
                                Text("No logged estimate yet")
                                    .foregroundStyle(Color.liftMuted)
                            }
                        }
                        .listRowBackground(Color.liftCard)
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                if let strengthGoalError {
                                    Text(strengthGoalError)
                                        .font(.caption)
                                        .foregroundStyle(Color.liftRed)
                                } else if !strengthGoalTargetDraft.isEmpty && strengthGoalDraftKilograms == nil {
                                    Text("Enter a target greater than zero.")
                                        .font(.caption)
                                        .foregroundStyle(Color.liftRed)
                                }
                                HStack(spacing: 12) {
                                    TextField("Target weight", text: $strengthGoalTargetDraft)
                                        .font(.title2.monospacedDigit())
                                        .keyboardType(.decimalPad)
                                        .disabled(savingStrengthGoal)
                                        .accessibilityLabel("Target weight")
                                    Text(appState.currentProfile.preferredUnit.shortLabel)
                                        .foregroundStyle(Color.liftMuted)
                                }
                                .frame(minHeight: LiftDesign.minimumTouchTarget)
                            }
                            .id("strength.goal.target")
                        } header: {
                            Text("Target estimated 1RM")
                        } footer: {
                            Text("The weight you aim to lift for one repetition.")
                        }
                        .listRowBackground(Color.liftCard)
                        if strengthGoalTargetsKilograms[exercise.id] != nil {
                            Section {
                                Button("Remove goal", role: .destructive) {
                                    var targets = strengthGoalTargetsKilograms
                                    targets.removeValue(forKey: exercise.id)
                                    saveStrengthGoalTargets(targets)
                                }
                                .disabled(savingStrengthGoal)
                            }
                            .listRowBackground(Color.liftCard)
                        }
                    }
                    .onChange(of: strengthGoalTargetDraft) {
                        DispatchQueue.main.async { goalScroll.scrollTo("strength.goal.target", anchor: .bottom) }
                    }
                    .onChange(of: strengthGoalError) {
                        DispatchQueue.main.async { goalScroll.scrollTo("strength.goal.target", anchor: .bottom) }
                    }
                }
                .foregroundStyle(Color.liftText)
                .scrollContentBackground(.hidden)
                .background(Color.liftBackground)
                .interactiveDismissDisabled(savingStrengthGoal)
                .navigationTitle("Strength goal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingStrengthGoalEditor = false }.disabled(savingStrengthGoal)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(savingStrengthGoal ? "Saving…" : "Save") {
                            guard let target = strengthGoalDraftKilograms else { return }
                            var targets = strengthGoalTargetsKilograms
                            targets[exercise.id] = target
                            saveStrengthGoalTargets(targets)
                        }
                        .disabled(savingStrengthGoal || strengthGoalDraftKilograms == nil)
                    }
                }
                .tint(Color.liftAccentText)
            }
        }
    }

    private func exerciseProgressSection(
        options: [TrainingExerciseCatalogItem]
    ) -> some View {
        let exerciseID = selectedProgressExerciseID ?? options.first?.id
        let exercise = options.first { $0.id == exerciseID }
        let showsSetup = exercise.map { MachineLoadType.applies(to: $0.equipment, trackingType: $0.trackingType) } ?? false
        let setupFilter: ExerciseHistorySetupFilter = showsSetup ? progressSetupFilter : .all
        let now = Date.now
        let periodDays = ["1M": 30, "3M": 90, "1Y": 365][selectedStrengthTrendPeriod]
        let comparisonStart: Date? = {
            guard selectedStrengthTrendPeriod == "Comparison" else { return nil }
            if progressComparisonScope == "Since date" { return progressComparisonStart }
            if progressComparisonScope == "Program", let plan = comparisonPlan {
                return appState.workoutPlanProgressionSettings.first { $0.planID == plan.id }?.startedAt
            }
            return nil
        }()
        let start = comparisonStart.map { Calendar.current.startOfDay(for: $0) }
            ?? periodDays.flatMap { Calendar.current.date(byAdding: .day, value: -$0 + 1, to: Calendar.current.startOfDay(for: now)) } ?? .distantPast
        let comparisonPlanID = selectedStrengthTrendPeriod == "Comparison" && progressComparisonScope == "Program" ? comparisonPlan?.id : nil
        let sessionIDs = selectedStrengthTrendPeriod == "Comparison" ? comparisonSessionIDs : nil
        let excludedPlanWorkoutIDs = Set(appState.trainingProgressStore.completedWorkouts
            .filter { workout in
                if let comparisonPlanID, workout.sourcePlanID != comparisonPlanID { return true }
                if let sessionIDs { return workout.sourceSessionID.map { !sessionIDs.contains($0) } ?? true }
                return false
            }
            .map(\.id))
        let recoveryIDs = Set(appState.trainingProgressStore.completedWorkouts
            .filter { $0.completedAt >= start && $0.completedAt <= now && appState.trainingProgressStore.isRecoveryWorkout($0) }
            .map(\.id))
        let setPoints = (exercise.map { appState.trainingProgressStore.exerciseProgressPoints(for: $0.id, preferredUnit: appState.currentProfile.preferredUnit, setupFilter: setupFilter) } ?? [])
            .filter { $0.date >= start && $0.date <= now && !($0.workoutID.map { recoveryIDs.contains($0) || excludedPlanWorkoutIDs.contains($0) } ?? false) }
        let usesRepetitions = exercise.map { [.bodyweightReps, .repsOnly].contains(ExerciseTrackingKind($0.trackingType)) } ?? false
        let repetitionPoints = ExerciseProgressSeries.dailyHighestRepetitions(from:
            (exercise.map { appState.trainingProgressStore.repetitionProgressPoints(for: $0.id, setupFilter: setupFilter) } ?? [])
                .filter { $0.date >= start && $0.date <= now && !($0.workoutID.map { recoveryIDs.contains($0) || excludedPlanWorkoutIDs.contains($0) } ?? false) }
        )
        let chartPoints = ExerciseProgressSeries.dailyHighest(from: setPoints)
        let estimatedMaxPoints = ExerciseProgressSeries.dailyHighestEstimatedOneRepMax(from: setPoints)
        let performances = exercise.map {
            appState.trainingProgressStore.exercisePerformances(since: .distantPast, through: now, planID: comparisonPlanID, sessionIDs: sessionIDs, exerciseID: $0.id, setupFilter: setupFilter)[$0.id, default: []]
        } ?? []
        let selectedPerformances = performances.filter { $0.workout.completedAt >= start }

        return VStack(alignment: .leading, spacing: 12) {
            AnyView(VStack(alignment: .leading, spacing: 4) {
                Button {
                    showingProgressExercisePicker = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(exercise?.name ?? "Exercise")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.liftAccentText)
                    }
                        .font(LiftTypography.sectionTitle)
                        .foregroundStyle(Color.liftText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: LiftDesign.minimumTouchTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tracker.progress.exercisePicker")
                .sheet(isPresented: $showingProgressExercisePicker) {
                    ProgressExercisePickerSheet(options: options, selectedID: selectedProgressExerciseID, title: "Choose exercise", preferredIDs: Set(appState.trainingProgressStore.recentExerciseIDs(limit: 20)), goalIDs: Set(strengthGoalTargetsKilograms.keys)) { exerciseID in
                        selectedProgressExerciseID = exerciseID
                        selectedExerciseWeightTrendDate = nil
                        selectedExerciseStrengthTrendDate = nil
                    }
                }
            })
            Picker("Exercise progress period", selection: $selectedStrengthTrendPeriod) {
                Text("1M").tag("1M")
                Text("3M").tag("3M")
                Text("1Y").tag("1Y")
                Text("All").tag("All")
                if progressComparisonScope != "Period" {
                    Text(progressComparisonScope == "Program" ? "Program" : "Since date").tag("Comparison")
                }
            }
            .pickerStyle(.segmented)
            if comparisonPlanID != nil, let plan = comparisonPlan {
                Text("\(plan.name) · \(progressComparisonSessionName ?? "All days") · Since \(start.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if showsSetup {
                ProgressMachineSetupPicker(selection: $progressSetupFilter)
            }

            if let latest = selectedPerformances.last(where: { !$0.completedSets.isEmpty }) ?? selectedPerformances.last {
                let previous = performances.last {
                    $0.workout.completedAt < latest.workout.completedAt && $0.matchesPrescription(of: latest)
                }
                let earlier = selectedPerformances.filter { !$0.completedSets.isEmpty }.periodComparison?.earlier
                let isPrescribed = latest.exercise.sourcePrescriptionID != nil || latest.workout.source == .planned
                Text(isPrescribed ? "Rep-range progression" : "Working-set progression")
                    .font(LiftTypography.cardTitle)
                ExerciseProgressComparison(
                    latest: latest, earlier: earlier, previous: previous,
                    showsPreviousMatch: isPrescribed, collapsesSetDetails: true
                )
            }

            if usesRepetitions {
                if let best = repetitionPoints.map(\.reps).max() {
                    Text("Best set · \(best) reps")
                        .font(LiftTypography.sectionTitle)
                    Chart(repetitionPoints) { point in
                        BarMark(x: .value("Day", point.date, unit: .day), y: .value("Reps", point.reps))
                            .foregroundStyle(Color.liftAccentText)
                            .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue("\(point.reps) reps")
                    }
                    .frame(height: 180)
                    Text("Best completed working set each day. Warm-ups and recovery workouts are excluded. The record and chart use the same selected date range.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    ForEach(repetitionPoints.suffix(5).reversed()) { point in
                        Button {
                            selectedCompletedWorkout = appState.trainingProgressStore.completedWorkouts.first { $0.id == point.workoutID }
                            focusedWorkoutSetID = point.id
                        } label: {
                            HStack {
                                Text(point.date, format: .dateTime.month(.abbreviated).day())
                                Spacer()
                                Text("\(point.reps) reps")
                                Image(systemName: "chevron.right")
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text("Complete a working set to see your rep record and daily trend.")
                        .foregroundStyle(Color.liftMuted)
                }
            } else if chartPoints.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Complete sets for this exercise to build its trend.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) { segment = .today }
                    } label: {
                        Label("Log this exercise", systemImage: "play.fill")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                StrengthExerciseCharts(
                    chartPoints: chartPoints,
                    estimatedMaxPoints: estimatedMaxPoints,
                    preferredUnit: appState.currentProfile.preferredUnit,
                    selectedExerciseStrengthTrendDate: $selectedExerciseStrengthTrendDate,
                    selectedExerciseWeightTrendDate: $selectedExerciseWeightTrendDate
                )
                StrengthSelectedPerformance(
                    chartPoints: chartPoints,
                    estimatedMaxPoints: estimatedMaxPoints,
                    selectedExerciseStrengthTrendDate: selectedExerciseStrengthTrendDate,
                    selectedExerciseWeightTrendDate: selectedExerciseWeightTrendDate,
                    selectedCompletedWorkout: $selectedCompletedWorkout,
                    focusedWorkoutSetID: $focusedWorkoutSetID
                )
                DisclosureGroup {
                    StrengthExerciseRecords(
                    exerciseID: exerciseID,
                    setupFilter: setupFilter,
                    setPoints: setPoints,
                    periodTitle: selectedStrengthTrendPeriod == "All" ? "all time" : selectedStrengthTrendPeriod == "Comparison" ? "selected comparison" : "last \(selectedStrengthTrendPeriod)",
                    selectedCompletedWorkout: $selectedCompletedWorkout,
                    focusedWorkoutSetID: $focusedWorkoutSetID
                    )
                } label: {
                    Text("Records and source workouts")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                .tint(Color.liftAccentText)
            }
            if let exercise, ExerciseTrackingKind(exercise.trackingType) == .weightReps {
                strengthGoalOverview(exercise: exercise, latestEstimate: estimatedMaxPoints.last)
            }
        }
        .padding(18)
        .liftSurface(radius: 20)
    }

    var strainAndInjurySection: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Strain & injuries")
                .font(LiftTypography.cardTitle)

            if let latestStrain = appState.latestStrainEntry {
                HStack(spacing: 10) {
                    Image(systemName: "heart.text.square.fill")
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                        .frame(width: 30, height: 30)
                        .background(Color.liftBlue.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Latest strain: \(latestStrain.strain)/10")
                            .font(LiftTypography.rowEmphasis)
                            .foregroundStyle(Color.liftText)
                        if !latestStrain.notes.isEmpty {
                            Text(latestStrain.notes)
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Text(latestStrain.occurredAt, style: .date)
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                .padding(12)
                .background(Color.liftCard)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            let recent = recentStrainEntries
            if !recent.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(recent.enumerated()), id: \.offset) { index, entry in
                        HStack(spacing: 10) {
                            Text(entry.occurredAt, format: .dateTime.month().day())
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.liftMuted)
                            Text("Strain")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.liftText)
                            Spacer()
                            Text("\(entry.strain)/10")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.liftAccentText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)

                        if index < recent.count - 1 {
                            Divider()
                                .overlay(Color.liftSeparator)
                                .padding(.leading, 90)
                        }
                    }
                }
                .background(Color.liftCard)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }

            let activeInjuries = appState.activeInjuries
            if activeInjuries.isEmpty {
                Text("No active injuries tracked.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            } else {
                VStack(spacing: 8) {
                    ForEach(activeInjuries) { injury in
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(Color.liftGold)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(injury.area): \(injury.description)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.liftText)
                                Text("Pain \(injury.intensity)/10")
                                    .font(.caption2)
                                    .foregroundStyle(Color.liftMuted)
                            }
                            Spacer()
                            Text(injury.status == .resolved ? "Resolved" : "Active")
                                .font(LiftTypography.compactEmphasis)
                                .foregroundStyle(injury.status == .resolved ? Color.liftGreen : Color.liftGold)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.liftOverlay, lineWidth: 1)
        }
    }

    private var completedTrainingHistoryWorkouts: [CompletedWorkout] {
        appState.trainingHistoryWorkouts
    }

    private var strengthGoalTargetsKilograms: [String: Double] {
        _ = strengthGoalsRevision
        guard let value = UserDefaults.standard.string(forKey: strengthGoalStorageKey),
              let data = value.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
    }

    private var strengthGoalStorageKey: String {
        "liftrank.strengthGoalTargetsKg.\(appState.currentProfile.id.uuidString)"
    }

    private func cacheStrengthGoalTargets(_ targets: [String: Double]) throws {
        let data = try JSONEncoder().encode(targets)
        UserDefaults.standard.set(String(decoding: data, as: UTF8.self), forKey: strengthGoalStorageKey)
        strengthGoalsRevision += 1
    }

    private func refreshStrengthGoalTargets() async {
        guard appState.isAuthenticated && !appState.isDemoMode, !savingStrengthGoal else { return }
        let userID = appState.currentProfile.id
        let revision = strengthGoalsRevision
        do {
            let remote = try await appState.fetchStrengthGoalTargets()
            guard appState.currentProfile.id == userID, !savingStrengthGoal, strengthGoalsRevision == revision else { return }
            if let remote {
                try cacheStrengthGoalTargets(remote)
            } else if !strengthGoalTargetsKilograms.isEmpty {
                try await appState.saveStrengthGoalTargets(strengthGoalTargetsKilograms)
            }
            strengthGoalError = nil
        } catch {
            guard appState.currentProfile.id == userID else { return }
            strengthGoalError = "Goals couldn’t sync. Your saved goals are still on this device. Try again when connected."
        }
    }

    private func saveStrengthGoalTargets(_ targets: [String: Double]) {
        guard !savingStrengthGoal else { return }
        savingStrengthGoal = true
        strengthGoalError = nil
        let userID = appState.currentProfile.id
        Task {
            defer { savingStrengthGoal = false }
            do {
                if appState.isAuthenticated && !appState.isDemoMode {
                    try await appState.saveStrengthGoalTargets(targets)
                }
                guard appState.currentProfile.id == userID else { return }
                try cacheStrengthGoalTargets(targets)
                showingStrengthGoalEditor = false
            } catch {
                guard appState.currentProfile.id == userID else { return }
                strengthGoalError = "Goal couldn’t be saved. Your entry is still here. Check your connection and try again."
            }
        }
    }

    private func loadStrengthGoalTargetDraft() {
        strengthGoalError = nil
        guard let exerciseID = strengthGoalExerciseID,
              let target = strengthGoalTargetsKilograms[exerciseID] else {
            strengthGoalTargetDraft = ""
            return
        }
        strengthGoalTargetDraft = MeasurementFormatting.convert(target, from: .kilograms, to: appState.currentProfile.preferredUnit)
            .formatted(.number.grouping(.never).precision(.fractionLength(0...1)))
    }

    private var strengthGoalDraftKilograms: Double? {
        let normalized = strengthGoalTargetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value > 0 else { return nil }
        return MeasurementFormatting.normalizeToKilograms(value, unit: appState.currentProfile.preferredUnit)
    }

    private var exerciseTrendOptions: [TrainingExerciseCatalogItem] {
        let recorded = Set(appState.trainingHistoryWorkouts.flatMap { $0.exercises.map(\.exerciseID) })
        return appState.trainingExerciseLibrary.filter {
            (!MockData.isRetiredExercise($0.id) || recorded.contains($0.id)) &&
            [.weightReps, .bodyweightReps, .repsOnly].contains(ExerciseTrackingKind($0.trackingType))
        }.sorted { $0.name < $1.name }
    }

    private var progressExerciseOptions: [TrainingExerciseCatalogItem] {
        appState.progressExerciseOptions()
    }

    private func syncWorkoutHistorySelection() {
        guard let mostRecent = completedTrainingHistoryWorkouts.max(by: { $0.completedAt < $1.completedAt }) else {
            selectedWorkoutHistoryDate = Calendar.current.startOfDay(for: .now)
            workoutHistoryMonth = Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
            return
        }
        if selectedWorkoutHistoryDate == nil {
            selectedWorkoutHistoryDate = Calendar.current.startOfDay(for: mostRecent.completedAt)
            workoutHistoryMonth = Calendar.current.dateInterval(of: .month, for: mostRecent.completedAt)?.start ?? mostRecent.completedAt
        }
    }

    private func syncProgressExerciseSelection() {
        let options = exerciseTrendOptions
        let optionIDs = Set(options.map(\.id))
        if let selectedProgressExerciseID, optionIDs.contains(selectedProgressExerciseID) {
            return
        }
        if selectedProgressExerciseID == nil, optionIDs.contains(storedProgressExerciseID) {
            selectedProgressExerciseID = storedProgressExerciseID
            return
        }
        let recentExerciseIDs = appState.trainingHistoryWorkouts.flatMap { $0.exercises.map(\.exerciseID) }
        selectedProgressExerciseID = recentExerciseIDs.first {
            optionIDs.contains($0) && (!appState.exerciseProgressPoints(for: $0).isEmpty || !appState.trainingProgressStore.repetitionProgressPoints(for: $0).isEmpty)
        } ?? options.first?.id
    }

    private var recentStrainEntries: [StrainEntry] {
        appState.strainEntries
            .sorted { $0.occurredAt > $1.occurredAt }
            .prefix(5)
            .map { $0 }
    }
}

// Separate bodies prevent the combined exercise builder from exhausting the device stack.
private struct RivalStrengthTrend: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedLift: String?
    @State private var inspected: Date?
    let days: Int

    var body: some View {
        let summary = appState.strengthTierSummary
        let series = appState.trainingProgressStore.tierHistory(days: days, submissions: appState.currentUserLifts)
        let available = summary.liftProgress.filter { $0.estimatedOneRepMaxKilograms != nil }
        let preferred = available.max { series[$0.id, default: []].count < series[$1.id, default: []].count }
        if let lift = available.first(where: { $0.id == selectedLift }) ?? preferred {
            let points = series[lift.id, default: []]
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Strength trend").font(LiftTypography.sectionTitle)
                        .accessibilityIdentifier("progress.tier")
                    Spacer()
                    Menu {
                        ForEach(available) { choice in
                            Button(choice.exerciseName) {
                                inspected = nil
                                selectedLift = choice.id
                            }
                        }
                    } label: {
                        Label(lift.exerciseName, systemImage: "chevron.up.chevron.down")
                            .font(.subheadline.bold()).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("progress.tier.lift")
                }
                if let latest = points.last, let first = points.first {
                    let visible = inspected.flatMap { date in
                        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                    } ?? latest
                    (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))) {
                        Text(weight(visible.kg)).font(.title.bold().monospacedDigit())
                        if visible.date != first.date {
                            let delta = visible.kg - first.kg
                            Text((delta > 0 ? "+" : "") + weight(delta))
                                .font(.subheadline.bold()).foregroundStyle(Color.liftAccentText)
                        }
                    }
                    Text("Estimated 1RM · \(visible.date.formatted(.dateTime.month().day()))")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                    if points.count > 1 {
                        graph(points, highlighted: visible.date)
                    } else {
                        Text("One result in this period. Another training day will start the line.").font(.caption)
                    }
                } else {
                    Text("No estimates in this period. Choose another lift or a longer range.").font(.subheadline)
                }
                Text(lift.id == "deadlift" ? "Includes workout sets and submitted lifts from both deadlift styles." : "Includes workout sets and submitted lifts.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                if let best = lift.estimatedOneRepMaxKilograms {
                    Text("\(lift.currentTier.label) · Best \(weight(best))").font(.subheadline.bold())
                    let bodyweight = RankingCalculator.poundsToKilograms(appState.trainingProgressStore.strengthBodyweightPounds())
                    if let next = lift.nextTier, let multiple = lift.nextThresholdMultiple, bodyweight > 0 {
                        ProgressView(value: lift.progressToNextTier).tint(Color.liftControlTint)
                            .accessibilityLabel("Progress to \(next.label)")
                        Text("\(next.label) at \(weight(multiple * bodyweight)) · \(multiple.formatted(.number.precision(.fractionLength(0...2))))× bodyweight")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    }
                }
            }
            .onChange(of: days) { inspected = nil }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: lift.id)
        }
    }

    private func weight(_ kg: Double) -> String {
        MeasurementFormatting.formatDisplayedWeight(kg, unit: appState.currentProfile.preferredUnit)
    }

    private func graph(_ points: [TierHistoryPoint], highlighted: Date) -> some View {
        let unit = appState.currentProfile.preferredUnit
        let low = MeasurementFormatting.displayWeight(points.map(\.kg).min() ?? 0, unit: unit)
        let bottom = max(0, low * 0.95)
        return Chart(points) { point in
            let x = PlottableValue.value("Date", point.date)
            let y = PlottableValue.value("Estimated 1RM (\(unit.shortLabel))", MeasurementFormatting.displayWeight(point.kg, unit: unit))
            AreaMark(x: x, yStart: .value("Base", bottom), yEnd: y)
                .foregroundStyle(LinearGradient(colors: [Color.liftControlTint.opacity(0.26), .clear], startPoint: .top, endPoint: .bottom))
                .accessibilityHidden(true)
            LineMark(x: x, y: y)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .foregroundStyle(Color.liftAccentText)
            if point.date == highlighted {
                PointMark(x: x, y: y).foregroundStyle(Color.liftAccentText).symbolSize(65)
            }
        }
        .frame(height: 132)
        .chartXScale(range: .plotDimension(padding: 9))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .chartXSelection(value: $inspected)
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
        }
        .accessibilityIdentifier("progress.tier.chart")
    }
}

private struct StrengthExerciseCharts: View {
    @State private var selectedMetric = "Estimated 1RM"
    let chartPoints: [ExerciseProgressPoint]
    let estimatedMaxPoints: [ExerciseProgressPoint]
    let preferredUnit: UnitSystem
    @Binding var selectedExerciseStrengthTrendDate: Date?
    @Binding var selectedExerciseWeightTrendDate: Date?

    var body: some View {
        let startingEstimatedMax = estimatedMaxPoints.first.map(ExerciseProgressSeries.estimatedOneRepMax)
        let latestEstimatedMax = estimatedMaxPoints.last.map(ExerciseProgressSeries.estimatedOneRepMax)
        let strengthIncrease = startingEstimatedMax.flatMap { start in
            latestEstimatedMax.map { $0 - start }
        }

        VStack(alignment: .leading, spacing: 12) {
            Picker("Trend metric", selection: $selectedMetric) {
                Text("Estimated 1RM").tag("Estimated 1RM")
                Text("Logged weight").tag("Logged weight")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("tracker.strength.trendMetric")
            .onChange(of: selectedMetric) {
                selectedExerciseStrengthTrendDate = nil
                selectedExerciseWeightTrendDate = nil
            }
            if selectedMetric == "Estimated 1RM" {
            if estimatedMaxPoints.isEmpty {
                Text("Estimated strength needs a completed weighted working set of 1–10 reps. Higher-rep sets still appear in load and volume records.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if estimatedMaxPoints.count == 1,
               let currentEstimatedMax = estimatedMaxPoints.first.map(ExerciseProgressSeries.estimatedOneRepMax) {
                ExerciseProgressMetric(
                    title: "Current estimated 1RM",
                    value: MeasurementFormatting.formatDisplayedWeight(currentEstimatedMax, unit: preferredUnit),
                    symbol: "scalemass.fill"
                )
                Text("Log this exercise in another workout to see an estimated 1RM trend.")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
            } else if let latestEstimatedMax, let strengthIncrease {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Latest estimated 1RM")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.liftMuted)
                    Text(MeasurementFormatting.formatDisplayedWeight(latestEstimatedMax, unit: preferredUnit))
                        .font(.largeTitle.weight(.bold).monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                    Text((strengthIncrease >= 0 ? "+" : "") + MeasurementFormatting.formatDisplayedWeight(strengthIncrease, unit: preferredUnit) + " since start")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(strengthIncrease > 0 ? Color.liftAccentText : strengthIncrease < 0 ? Color.orange : Color.liftMuted)
                    if let first = estimatedMaxPoints.first, let last = estimatedMaxPoints.last {
                        Text("\(first.date.formatted(date: .abbreviated, time: .omitted)) – \(last.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                }
                Text("Estimated 1RM trend")
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.top, 2)

                Chart(estimatedMaxPoints) { point in
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Estimated 1RM", MeasurementFormatting.displayWeight(ExerciseProgressSeries.estimatedOneRepMax(point), unit: preferredUnit))
                    )
                    .foregroundStyle(Color.liftAccentText)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    PointMark(
                        x: .value("Date", point.date),
                        y: .value("Estimated 1RM", MeasurementFormatting.displayWeight(ExerciseProgressSeries.estimatedOneRepMax(point), unit: preferredUnit))
                    )
                    .foregroundStyle(Color.liftAccentText)
                    .symbolSize(24)
                }
                .frame(height: 190)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .chartXScale(range: .plotDimension(padding: 12))
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxisLabel(preferredUnit.shortLabel, position: .trailing)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                            .foregroundStyle(Color.liftMuted.opacity(0.25))
                        AxisValueLabel().foregroundStyle(Color.liftMuted)
                    }
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day(), collisionResolution: .greedy)
                        .foregroundStyle(Color.liftMuted)
                } }
                .accessibilityRepresentation {
                    VStack(alignment: .leading) {
                        ForEach(estimatedMaxPoints) { point in
                            Button {
                                selectedExerciseStrengthTrendDate = point.date
                            } label: {
                                Text("\(point.date.formatted(date: .abbreviated, time: .omitted)), estimated one-rep max \(MeasurementFormatting.formatDisplayedWeight(ExerciseProgressSeries.estimatedOneRepMax(point), unit: preferredUnit))")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .accessibilityIdentifier("tracker.strength.estimatedMaxChart")
                .chartXSelection(value: $selectedExerciseStrengthTrendDate)
                .chartGesture { proxy in
                    SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
                }
                .onChange(of: selectedExerciseStrengthTrendDate) { _, selection in
                    if selection != nil { selectedExerciseWeightTrendDate = nil }
                }
            }

            } else {
            if let latest = chartPoints.last {
                Text(MeasurementFormatting.formatRecordedWeight(MeasurementFormatting.convert(latest.weight, from: latest.unit, to: preferredUnit), unit: preferredUnit) + " × \(latest.reps) reps")
                    .font(.largeTitle.weight(.bold).monospacedDigit())
                Text("Latest logged set · \(latest.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            Text("Logged weight trend")
                .font(LiftTypography.compactEmphasis)
                .foregroundStyle(Color.liftMuted)
                .padding(.top, 2)
            Text(chartPoints.count == 1
                ? "One workout logged; record this exercise again to compare sessions."
                : "Tap a point to view its workout.")
                .font(.caption2)
                .foregroundStyle(Color.liftMuted)

            Chart(chartPoints) { point in
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Weight", MeasurementFormatting.convert(point.weight, from: point.unit, to: preferredUnit))
                )
                .foregroundStyle(Color.liftAccentText)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                PointMark(
                    x: .value("Date", point.date),
                    y: .value("Weight", MeasurementFormatting.convert(point.weight, from: point.unit, to: preferredUnit))
                )
                .foregroundStyle(Color.liftAccentText)
                .symbolSize(24)
            }
            .frame(height: 190)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .chartXScale(range: .plotDimension(padding: 12))
            .chartYScale(domain: .automatic(includesZero: false))
            .chartYAxisLabel(preferredUnit.shortLabel, position: .trailing)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                        .foregroundStyle(Color.liftMuted.opacity(0.25))
                    AxisValueLabel().foregroundStyle(Color.liftMuted)
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) {
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), collisionResolution: .greedy)
                    .foregroundStyle(Color.liftMuted)
            } }
            .accessibilityRepresentation {
                VStack(alignment: .leading) {
                    ForEach(chartPoints) { point in
                        Button {
                            selectedExerciseWeightTrendDate = point.date
                        } label: {
                            Text("\(point.date.formatted(date: .abbreviated, time: .omitted)), best logged set \(MeasurementFormatting.formatRecordedWeight(point.weight, unit: point.unit)) for \(point.reps) reps")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .accessibilityIdentifier("tracker.strength.weightChart")
            .chartXSelection(value: $selectedExerciseWeightTrendDate)
            .chartGesture { proxy in
                SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
            }
            .onChange(of: selectedExerciseWeightTrendDate) { _, selection in
                if selection != nil { selectedExerciseStrengthTrendDate = nil }
            }
            }

            DisclosureGroup {
                if let startingEstimatedMax {
                    Text("Starting estimate: \(MeasurementFormatting.formatDisplayedWeight(startingEstimatedMax, unit: preferredUnit)) · \(estimatedMaxPoints.count) logged training days")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Text("Estimated 1RM is calculated from completed weighted working sets of 1–10 reps. Change compares the first and latest eligible training days in the selected range, using the dates shown above. Recovery/deload workouts are excluded here and remain available in Library history.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.top, 6)
            } label: {
                Text("About this trend")
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
            }
            .tint(Color.liftAccentText)
        }
    }
}

private struct StrengthSelectedPerformance: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let chartPoints: [ExerciseProgressPoint]
    let estimatedMaxPoints: [ExerciseProgressPoint]
    let selectedExerciseStrengthTrendDate: Date?
    let selectedExerciseWeightTrendDate: Date?
    @Binding var selectedCompletedWorkout: CompletedWorkout?
    @Binding var focusedWorkoutSetID: UUID?

    var body: some View {
        let selectedStrengthTrendPoint = selectedExerciseStrengthTrendDate.flatMap { selection in
            estimatedMaxPoints.min {
                abs($0.date.timeIntervalSince(selection)) < abs($1.date.timeIntervalSince(selection))
            }
        }
        let selectedWeightTrendPoint = selectedExerciseWeightTrendDate.flatMap { selection in
            chartPoints.min {
                abs($0.date.timeIntervalSince(selection)) < abs($1.date.timeIntervalSince(selection))
            }
        }
        Group {
            if let selectedPoint = selectedWeightTrendPoint ?? selectedStrengthTrendPoint,
               let workoutID = selectedPoint.workoutID,
               let workout = appState.trainingHistoryWorkouts.first(where: { $0.id == workoutID }) {
                if let set = workout.sets.first(where: { $0.id == selectedPoint.id }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Selected performance")
                            .font(LiftTypography.compactEmphasis)
                        Text(LiftTimeFormatter.shortDateNoTime(workout.completedAt))
                            .font(.caption2)
                            .foregroundStyle(Color.liftMuted)
                        (dynamicTypeSize.isAccessibilitySize
                         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                         : AnyLayout(HStackLayout(spacing: 10))) {
                            if let weight = set.weight {
                                Text(MeasurementFormatting.formatDisplayedWeight(
                                    MeasurementFormatting.normalizeToKilograms(weight, unit: set.recordedUnit),
                                    unit: appState.currentProfile.preferredUnit
                                ))
                                    .font(.caption.weight(.bold).monospacedDigit())
                            }
                            if let reps = set.reps {
                                Text("× \(reps) reps")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            }
                            if let weight = set.weight, let reps = set.reps {
                                Text("\(MeasurementFormatting.formatRecordedVolume(weight * Double(reps), recordedUnit: set.recordedUnit, preferredUnit: appState.currentProfile.preferredUnit)) volume")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.liftMuted)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.liftScrim)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityElement(children: .combine)
                }

                Button {
                    selectedCompletedWorkout = workout
                    focusedWorkoutSetID = selectedPoint.id
                } label: {
                    Label(
                        "View workout · \(LiftTimeFormatter.shortDateNoTime(workout.completedAt))",
                        systemImage: "arrow.up.right.square"
                    )
                    .font(LiftTypography.compactEmphasis)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.liftAccentText)
                .frame(minHeight: LiftDesign.minimumTouchTarget)
                .accessibilityHint("Opens the workout containing this exercise performance")
            }
        }
    }
}

private struct StrengthExerciseRecords: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let exerciseID: String?
    let setupFilter: ExerciseHistorySetupFilter
    let setPoints: [ExerciseProgressPoint]
    let periodTitle: String
    @Binding var selectedCompletedWorkout: CompletedWorkout?
    @Binding var focusedWorkoutSetID: UUID?

    var body: some View {
        let prs = MeasurementFormatting.bestPRsByReps(from: setPoints)
        let records = exerciseID.map { appState.exerciseRecords(for: $0, setupFilter: setupFilter) }
        Group {
            if !prs.isEmpty {
                Text("Best sets by rep range · \(periodTitle)")
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.top, 2)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                    ForEach(prs.prefix(4), id: \.reps) { pr in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(pr.reps)-rep PR")
                                .font(.caption2)
                                .foregroundStyle(Color.liftMuted)
                            Text("\(RankingCalculator.format(pr.weight)) \(pr.unit.shortLabel)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.liftText)
                            let source = setPoints.filter { $0.reps == pr.reps }.max {
                                MeasurementFormatting.normalizeToKilograms($0.weight, unit: $0.unit) < MeasurementFormatting.normalizeToKilograms($1.weight, unit: $1.unit)
                            }
                            recordSource(source?.workoutID)

                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(Color.liftScrim)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
            }

            if let records,
               let bestSetVolume = records.bestSetVolumeKilograms,
               let bestSessionVolume = records.bestSessionVolumeKilograms {
                (dynamicTypeSize.isAccessibilitySize
                 ? AnyLayout(VStackLayout(spacing: 8))
                 : AnyLayout(HStackLayout(alignment: .top, spacing: 8))) {
                    VStack(alignment: .leading) {
                        ExerciseProgressMetric(
                            title: "Best set volume · all time",
                            value: MeasurementFormatting.formatDisplayedWeight(bestSetVolume, unit: appState.currentProfile.preferredUnit) + " × reps",
                            symbol: "square.stack.3d.up.fill"
                        )
                        recordSource(records.setVolumeWorkoutID)
                    }
                    VStack(alignment: .leading) {
                        ExerciseProgressMetric(
                            title: "Best session volume · all time",
                            value: MeasurementFormatting.formatDisplayedWeight(bestSessionVolume, unit: appState.currentProfile.preferredUnit) + " × reps",
                            symbol: "chart.bar.fill"
                        )
                        recordSource(records.sessionVolumeWorkoutID)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }
    @ViewBuilder
    private func recordSource(_ workoutID: UUID?) -> some View {
        if let workoutID, let workout = appState.trainingHistoryWorkouts.first(where: { $0.id == workoutID }) {
            Button {
                focusedWorkoutSetID = nil
                selectedCompletedWorkout = workout
            } label: {
                Label("\(workout.completedAt.formatted(date: .abbreviated, time: .omitted)) · View workout", systemImage: "arrow.up.right")
                    .font(.caption2).frame(minHeight: LiftDesign.minimumTouchTarget)
            }
            .buttonStyle(.plain).foregroundStyle(Color.liftAccentText)
        }
    }

}

private struct ExerciseProgressMetric: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(LiftTypography.compactEmphasis)
                .foregroundStyle(Color.liftAccentText)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.liftMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.85)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        }
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .padding(9)
        .background(Color.liftCardRaised.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ProgressExercisePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let options: [TrainingExerciseCatalogItem]
    let selectedID: String?
    var title = "Choose exercise"
    var preferredIDs: Set<String> = []
    var goalIDs: Set<String> = []
    var usesPlanCatalog = false
    var onCancel: () -> Void = {}
    let onSelect: (String) -> Void
    @State private var searchText = ""

    private var filteredOptions: [TrainingExerciseCatalogItem] {
        if usesPlanCatalog, !MockData.updatedTrainingWritesEnabled {
            return ExerciseCatalogSearch.searchPicker(exercises: options, query: searchText, picker: .plan).map(\.exercise)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return options.sorted {
                if preferredIDs.contains($0.id) != preferredIDs.contains($1.id) { return preferredIDs.contains($0.id) }
                return $0.name < $1.name
            }
        }
        return options.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
                $0.equipment.localizedCaseInsensitiveContains(query) ||
                $0.resolvedMuscleProfile.primaryDescription.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List(filteredOptions) { exercise in
                Button {
                    onSelect(exercise.id)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(exercise.name).foregroundStyle(Color.liftText)
                            Text("\(exercise.equipment) · \(exercise.resolvedMuscleProfile.primaryDescription)")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                        }
                        Spacer()
                        if goalIDs.contains(exercise.id) {
                            Text("Goal set").font(.caption).foregroundStyle(Color.liftMuted)
                        }
                        if exercise.id == selectedID {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.liftAccentText)
                        }
                    }
                }
                .listRowBackground(Color.liftCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.liftBackground)
            .searchable(text: $searchText, prompt: "Search exercises")
            .overlay {
                if filteredOptions.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onCancel(); dismiss() } }
            }
        }
    }
}

private struct ExerciseProgressComparison: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let latest: ExerciseWorkoutPerformance
    let earlier: ExerciseWorkoutPerformance?
    var previous: ExerciseWorkoutPerformance? = nil
    var showsPreviousMatch = false
    var trend: [ExerciseProgressPoint] = []
    var showsSummary = true
    var collapsesSetDetails = false

    private var sessions: [(performance: ExerciseWorkoutPerformance, title: String)] {
        var sessions = [(latest, "Latest workout")]
        if let earlier {
            sessions.append((earlier, previous?.workout.id == earlier.workout.id ? "Previous matching workout" : "First training day"))
        }
        if let previous, previous.workout.id != earlier?.workout.id {
            sessions.append((previous, "Previous matching workout"))
        }
        return sessions
    }

    var body: some View {
        let comparison = earlier ?? previous
        VStack(alignment: .leading, spacing: 12) {
            if showsSummary, let comparison {
                let change = latest.change(from: comparison)
                VStack(alignment: .leading, spacing: 3) {
                    Text(change.title).font(.subheadline.weight(.semibold))
                    Text("\(change.detail) · \(latest.effortComparison(with: comparison))")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                }
            }
            if trend.count > 1 {
                let usesReps = latest.trackingKind != .weightReps
                let metric = usesReps ? "Best reps" : "Estimated 1RM"
                Text(metric).font(.caption.weight(.semibold))
                Chart(trend) { point in
                    let value = usesReps ? Double(point.reps) : MeasurementFormatting.displayWeight(
                        ExerciseProgressSeries.estimatedOneRepMax(point), unit: appState.currentProfile.preferredUnit
                    )
                    LineMark(x: .value("Date", point.date), y: .value(metric, value))
                }
                .foregroundStyle(Color.liftAccentText)
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 65)
                .accessibilityLabel(metric + " trend")
            }
            if collapsesSetDetails {
                VStack(spacing: 0) {
                    ForEach(sessions, id: \.performance.workout.id) { session in
                        workoutLink(session.performance, label: session.title)
                    }
                }
                DisclosureGroup {
                    ForEach(sessions, id: \.performance.workout.id) { session in
                        resultDetails(session.performance) {
                            Text(session.title).font(.caption.weight(.semibold))
                        }
                        .padding(.top, 5)
                    }
                } label: {
                    Text("Set details")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                .tint(Color.liftAccentText)
                .accessibilityIdentifier("tracker.progress.setDetails")
            } else {
                ForEach(sessions, id: \.performance.workout.id) { session in
                    resultDetails(session.performance) {
                        workoutLink(session.performance, label: session.title)
                    }
                }
            }
            if showsPreviousMatch, previous == nil {
                Text("No previous workout with the same prescription")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private func workoutLink(_ performance: ExerciseWorkoutPerformance, label: String) -> some View {
        NavigationLink {
            CompletedWorkoutDetailView(workout: performance.workout, isPresentedModally: false)
        } label: {
            HStack(spacing: 8) {
                (dynamicTypeSize.isAccessibilitySize
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                 : AnyLayout(HStackLayout(spacing: 8))) {
                    Text(label)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    Text(performance.workout.completedAt, format: .dateTime.month(.abbreviated).day().year())
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.caption.weight(.semibold))
            .frame(minHeight: LiftDesign.minimumTouchTarget)
            .contentShape(Rectangle())
        }
    }

    private func resultDetails<Heading: View>(
        _ performance: ExerciseWorkoutPerformance,
        @ViewBuilder heading: () -> Heading
    ) -> some View {
        let exercise = performance.exercise
        let unit = appState.currentProfile.preferredUnit
        return VStack(alignment: .leading, spacing: 5) {
            heading()
            if exercise.sourcePrescriptionID != nil || performance.workout.source == .planned {
                let target = [
                    "\(exercise.targetSets) sets × \(exercise.targetReps) reps",
                    exercise.targetLoadKilograms.map { MeasurementFormatting.formatDisplayedWeight($0, unit: unit) },
                    exercise.targetRIR.map { "RPE \(10 - $0) (\($0) RIR)" }
                ].compactMap { $0 }.joined(separator: " · ")
                Text("Target · \(target)")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                if let range = performance.prescribedReps {
                    let inRange = performance.completedSets.filter { $0.reps.map(range.contains) == true }.count
                    Text("\(performance.completedSets.count) of \(exercise.targetSets) prescribed sets logged · \(inRange) in rep range")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                }
            }
            ForEach(performance.sets) { set in
                let rpe = set.rpe.flatMap { (1...10).contains($0) ? $0 : nil }
                VStack(alignment: .leading, spacing: 2) {
                    if set.isComplete {
                        let hasResult = (set.reps ?? 0) > 0 && (!performance.trackingKind.requiresWeight || set.weight != nil)
                        let value = hasResult
                            ? MeasurementFormatting.workoutSetText(set: set, trackingKind: performance.trackingKind, preferredUnit: unit)
                            : "Result unrecorded"
                        Text("Set \(set.setNumber) · \(value)")
                            .monospacedDigit()
                        Text(rpe.map { "RPE \($0)" } ?? "RPE unrecorded")
                            .foregroundStyle(Color.liftMuted)
                    } else {
                        Text("Set \(set.setNumber) · Incomplete").foregroundStyle(Color.liftMuted)
                    }
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, collapsesSetDetails ? 10 : 0)
        .padding(.bottom, 10)
        .background(Color.liftScrim, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct ProgressFilterPicker<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: options)
        } label: {
            HStack(spacing: 8) {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: LiftDesign.minimumTouchTarget)
            .liftSurface(radius: 10, raised: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

private struct ProgressMachineSetupPicker: View {
    @Binding var selection: ExerciseHistorySetupFilter

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressFilterPicker(title: "Machine setup", value: selection.title, selection: $selection) {
                ForEach(MachineLoadType.allCases) { type in
                    Text(type.rawValue).tag(ExerciseHistorySetupFilter.setup(type))
                }
                Text("Setup not recorded").tag(ExerciseHistorySetupFilter.setup(nil))
            }
            .accessibilityIdentifier("tracker.progress.machineSetup")
            Text("Filters machine and cable comparisons only. Logged workouts stay unchanged.")
                .font(.caption).foregroundStyle(Color.liftMuted)
            if selection == .setup(.other) || selection == .setup(nil) {
                Text("These entries may use different machines. Recorded changes do not establish comparable performance.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }
}

struct TrainingRecapView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var setupFilter: ExerciseHistorySetupFilter
    @State var period = "Month"
    @Environment(\.colorScheme) private var colorScheme
    @State private var reviewImage: Image?
    @State private var selectedDate = Date.now
    @State private var showingExport = false
    @State private var exportDocument = WorkoutHistoryCSVDocument(text: "")
    @State private var exportError: String?

    private var component: Calendar.Component {
        switch period { case "Week": .weekOfYear; case "Year": .year; default: .month }
    }
    private var interval: DateInterval? { Calendar.current.dateInterval(of: component, for: selectedDate) }
    private var periodTitle: String {
        if period == "Week", let interval { return dateRange(interval) }
        return selectedDate.formatted(period == "Year" ? .dateTime.year() : .dateTime.month(.wide).year())
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Picker("Recap period", selection: $period) {
                            Text("Week").tag("Week")
                            Text("Month").tag("Month")
                            Text("Year").tag("Year")
                        }
                        .pickerStyle(.segmented)
                        HStack {
                            Button { movePeriod(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                                .accessibilityLabel("Previous period")
                            Spacer()
                            Text(periodTitle).font(LiftTypography.cardTitle)
                            Spacer()
                            Button { movePeriod(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                                .accessibilityLabel("Next period")
                                .disabled(interval.map { $0.end > .now } ?? true)
                        }
                        if let interval {
                            let recap = appState.trainingProgressStore.trainingRecap(in: interval)
                            let planned = appState.plannedMuscleWorkload(in: interval)
                            if recap.workoutCount == 0 {
                                ContentUnavailableView("No workouts recorded", systemImage: "calendar", description: Text("Choose another \(period.lowercased()) to review your training."))
                            } else {
                                if period == "Week" {
                                    weeklyReview(recap, interval: interval)
                                    DisclosureGroup("Session averages and volume") { summary(recap, interval: interval) }
                                } else {
                                    summary(recap, interval: interval)
                                }
                                exerciseChanges(interval: interval)
                                comparison(recap, interval: interval)
                                mostTrained(recap)
                            }
                            if !planned.isEmpty {
                                LiftCard {
                                    DisclosureGroup("Planned primary sets") {
                                        VStack(alignment: .leading, spacing: 10) {
                                            if let plan = appState.selectedWorkoutPlan {
                                                Text(plan.name).font(.caption).foregroundStyle(Color.liftMuted)
                                            }
                                            PlannedMuscleWorkloadRows(workload: planned)
                                        }
                                        .padding(.top, 8)
                                    }
                                }
                            }
                        }
                        Button {
                            exportDocument = WorkoutHistoryCSVDocument(text: appState.trainingProgressStore.workoutHistoryCSV())
                            exportError = nil
                            showingExport = true
                        } label: {
                            Label("Export all workout history (CSV)", systemImage: "square.and.arrow.up")
                                .frame(minHeight: 44)
                        }
                        .disabled(appState.completedWorkouts.isEmpty)
                        Text("Includes all dates and saved sets, including warm-ups and unfinished sets.")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                        if let exportError { Text(exportError).font(.caption).foregroundStyle(Color.liftRed) }
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Training recap")
            .onChange(of: appState.currentProfile.id) { dismiss() }
            .sheet(isPresented: Binding(get: { reviewImage != nil }, set: { if !$0 { reviewImage = nil } })) {
                NavigationStack {
                    if let reviewImage {
                        VStack(spacing: 20) {
                            reviewImage.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22))
                            ShareLink(item: reviewImage, preview: SharePreview("My Lift Rivals week", image: reviewImage)) {
                                Label("Share weekly review", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                            }
                        }
                        .padding()
                        .navigationTitle("Share preview")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Close") { self.reviewImage = nil } }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) } }
            .fileExporter(isPresented: $showingExport, document: exportDocument, contentType: .commaSeparatedText, defaultFilename: "Lift-Rivals-All-Workout-History") { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
        }
    }

    private func weeklyReview(_ recap: TrainingRecapSummary, interval: DateInterval) -> some View {
        let week = appState.trainingProgressStore.homeWeeklySummary(
            referenceDate: interval.start, currentWeek: nil, preferredUnit: appState.currentProfile.preferredUnit
        )
        let records = WorkoutPRDetector.completedRecordCount(
            workouts: appState.completedWorkouts, existingLifts: appState.currentUserLifts, countingIn: interval
        )
        let unit = appState.currentProfile.preferredUnit.shortLabel
        let volume = week.volume.formatted(.number.precision(.fractionLength(0)))
        let details = "\(recap.workingSetCount) working sets · \(volume) \(unit)"
        let card = VStack(alignment: .leading, spacing: 14) {
            Label("Lift Rivals  ·  Weekly review", systemImage: "dumbbell.fill")
                .font(.subheadline.bold()).foregroundStyle(Color.liftAccentText)
            Text("\(dateRange(interval)) · \(interval.start.formatted(.dateTime.weekday(.abbreviated)))–\(interval.end.addingTimeInterval(-1).formatted(.dateTime.weekday(.abbreviated)))")
                .font(.caption.weight(.medium)).foregroundStyle(Color.liftMuted)
            Text("\(recap.workoutCount) \(recap.workoutCount == 1 ? "workout" : "workouts") on \(recap.trainingDayCount) \(recap.trainingDayCount == 1 ? "day" : "days")")
                .font(.title2.bold())
            HStack {
                ForEach(week.points) { point in
                    VStack(spacing: 6) {
                        Text(point.date, format: .dateTime.weekday(.narrow))
                            .font(.caption.weight(.medium))
                        Image(systemName: point.count > 0 ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(point.count > 0 ? Color.liftAccentText : Color.liftMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(point.date, format: .dateTime.weekday(.wide)))
                    .accessibilityValue(point.count > 0 ? "Trained" : "No workout")
                }
            }
            Text("\(details) · \(MeasurementFormatting.shortDurationText(recap.duration))")
                .font(.subheadline.weight(.medium)).monospacedDigit()
            Label("\(records) \(records == 1 ? "personal record" : "personal records")", systemImage: "trophy.fill")
                .font(.headline).foregroundStyle(Color.liftAccentText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.liftText)
        .padding(18)
        .background(LinearGradient(colors: [Color.liftControlTint.opacity(0.18), .clear],
                                   startPoint: .topTrailing, endPoint: .bottomLeading))
        .background(Color.liftCard)

        return VStack(alignment: .leading, spacing: 8) {
            card.clipShape(RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous))
            Text("Records include first marks and new bests for a lift and rep count. Sharing includes only the card above.")
                .font(.caption).foregroundStyle(Color.liftMuted)
            Button {
                let renderer = ImageRenderer(content: card.frame(width: 390).environment(\.colorScheme, colorScheme)
                    .environment(\.dynamicTypeSize, .large))
                renderer.scale = 3
                if let image = renderer.uiImage {
                    reviewImage = Image(uiImage: image)
                } else {
                    exportError = "Couldn’t prepare this week’s card. Try again."
                }
            } label: {
                Label("Preview & share week", systemImage: "square.and.arrow.up")
                    .font(.subheadline.bold()).frame(minHeight: 44)
            }
            .accessibilityIdentifier("recap.preview")
        }
    }

    private func summary(_ recap: TrainingRecapSummary, interval: DateInterval) -> some View {
        LiftCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(interval.end > .now ? "Training so far" : "Training summary").font(LiftTypography.cardTitle)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                    ForEach([("Workouts", recap.workoutCount), ("Days trained", recap.trainingDayCount), ("Working sets", recap.workingSetCount), ("Exercises", recap.exerciseCount)], id: \.0) { metric in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(metric.1.formatted()).font(.headline.monospacedDigit())
                            Text(metric.0).font(.caption).foregroundStyle(Color.liftMuted)
                        }.accessibilityElement(children: .combine)
                    }
                }
                Text("Days trained counts each date once, even with multiple workouts. Warm-ups and unfinished sets are excluded.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                Divider()
                let unit = appState.currentProfile.preferredUnit
                let volume = MeasurementFormatting.convert(recap.volumeKilograms, from: .kilograms, to: unit)
                LabeledContent("Lifting volume", value: "\(Int(volume.rounded()).formatted()) \(unit.shortLabel)")
                    .font(.subheadline.weight(.semibold))
                Text("Weight × reps, totaled across this period’s working sets. Excludes bodyweight, assisted, and timed exercises.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                DisclosureGroup("More training details") {
                    VStack(spacing: 8) {
                        LabeledContent("Average workout", value: MeasurementFormatting.shortDurationText(recap.averageWorkoutDuration))
                        LabeledContent("Sets per workout", value: recap.averageSetsPerWorkout.formatted(.number.precision(.fractionLength(0...1))))
                        LabeledContent("Training time", value: "\(Int(recap.duration / 3600))h \(Int(recap.duration / 60) % 60)m")
                    }.font(.subheadline).padding(.top, 8)
                }
            }
        }
    }

    private func exerciseChanges(interval: DateInterval) -> some View {
        let store = appState.trainingProgressStore
        let performances = store.exercisePerformances(since: interval.start, through: min(.now, interval.end), setupFilter: setupFilter)
        let trends = appState.trainingExerciseLibrary.compactMap { exercise in
            let comparison = performances[exercise.id, default: []].filter {
                $0.workout.completedAt < interval.end && !$0.completedSets.isEmpty
            }.periodComparison
            return comparison.map { (exercise: exercise, earlier: $0.earlier, latest: $0.latest) }
        }.sorted { $0.exercise.name < $1.exercise.name }
        let charts = Dictionary(uniqueKeysWithValues: store.recapExerciseTrends(in: interval, setupFilter: setupFilter).map { ($0.exercise.id, $0.points) })
        return LiftCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Exercise changes").font(LiftTypography.cardTitle)
                ProgressMachineSetupPicker(selection: $setupFilter)
                Text("First to latest training day in this \(period.lowercased()).")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                if trends.isEmpty {
                    Text("Record eligible sets on two different days for the same exercise to see changes here.")
                        .font(.subheadline)
                }
                ForEach(Array(trends.prefix(3)), id: \.exercise.id) { trend in
                    let change = trend.latest.change(from: trend.earlier)
                    DisclosureGroup {
                        ExerciseProgressComparison(latest: trend.latest, earlier: trend.earlier, trend: charts[trend.exercise.id, default: []], showsSummary: false)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(trend.exercise.name).font(.subheadline.weight(.semibold))
                            Text("\(change.title) · \(change.detail)")
                                .font(.caption)
                            Text(trend.latest.effortComparison(with: trend.earlier))
                                .font(.caption).foregroundStyle(Color.liftMuted)
                        }
                    }
                }
                if trends.count > 3 {
                    NavigationLink("View all \(trends.count) exercise trends") {
                        AppBackground {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(periodTitle).font(LiftTypography.cardTitle)
                                    Text("Machine setup · \(setupFilter.title)").font(.caption).foregroundStyle(Color.liftMuted)
                                    ForEach(trends, id: \.exercise.id) { trend in
                                        Text(trend.exercise.name).font(.headline)
                                        ExerciseProgressComparison(latest: trend.latest, earlier: trend.earlier, trend: charts[trend.exercise.id, default: []])
                                        Divider()
                                    }
                                }.padding(18)
                            }
                        }.navigationTitle("Exercise changes")
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder private func comparison(_ recap: TrainingRecapSummary, interval: DateInterval) -> some View {
        if let previousStart = Calendar.current.date(byAdding: component, value: -1, to: interval.start) {
            let elapsed = min(interval.end, Date.now).timeIntervalSince(interval.start)
            let previousEnd = interval.end <= .now ? interval.start : min(previousStart.addingTimeInterval(max(0, elapsed)), interval.start)
            let previousInterval = DateInterval(start: previousStart, end: previousEnd)
            let previous = appState.trainingProgressStore.trainingRecap(in: previousInterval)
            if previous.workoutCount > 0 {
                LiftCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Activity comparison").font(LiftTypography.cardTitle)
                        Text("\(dateRange(previousInterval)) → \(dateRange(DateInterval(start: interval.start, end: min(interval.end, .now))))")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                        if interval.end > .now { Text("Same elapsed portion of each period").font(.caption).foregroundStyle(Color.liftMuted) }
                        ForEach([("Workouts", previous.workoutCount, recap.workoutCount), ("Days trained", previous.trainingDayCount, recap.trainingDayCount), ("Working sets", previous.workingSetCount, recap.workingSetCount)], id: \.0) { metric in
                            LabeledContent(metric.0, value: "\(metric.1) → \(metric.2) (\((metric.2 - metric.1).formatted(.number.sign(strategy: .always()))))")
                                .font(.subheadline)
                        }
                    }
                }
            } else {
                Text("No recorded workouts in \(dateRange(previousInterval)) to compare.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private func mostTrained(_ recap: TrainingRecapSummary) -> some View {
        let names = recap.exerciseSetCounts.keys.sorted {
            let left = recap.exerciseSetCounts[$0, default: 0], right = recap.exerciseSetCounts[$1, default: 0]
            return left == right ? $0 < $1 : left > right
        }
        return LiftCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Top \(min(5, names.count)) exercises by working sets").font(LiftTypography.cardTitle)
                ForEach(Array(names.prefix(5)), id: \.self) { name in
                    LabeledContent(name, value: "\(recap.exerciseSetCounts[name, default: 0]) sets").font(.subheadline)
                }
                if names.count > 5 {
                    NavigationLink("View all \(names.count) exercises") {
                        List(names, id: \.self) { name in
                            LabeledContent(name, value: "\(recap.exerciseSetCounts[name, default: 0]) sets")
                        }.navigationTitle(periodTitle)
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    private func dateRange(_ interval: DateInterval) -> String {
        let end = max(interval.start, interval.end.addingTimeInterval(-1))
        return "\(interval.start.formatted(.dateTime.month(.abbreviated).day().year())) – \(end.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    private func movePeriod(_ amount: Int) {
        guard let start = interval?.start, let date = Calendar.current.date(byAdding: component, value: amount, to: start) else { return }
        selectedDate = min(date, .now)
    }
}

private struct WorkoutHistoryCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let value = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = value
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct ExerciseScreenerTile: View {
    let exercise: TrainingExerciseCatalogItem
    let performances: [ExerciseWorkoutPerformance]
    let unit: UnitSystem
    let isPinned: Bool

    var body: some View {
        HStack(spacing: 12) {
            ExerciseCatalogIcon(exercise: exercise).accessibilityHidden(true)
            details
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftMuted)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Color.liftText)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Color.liftSeparator.frame(height: 0.5).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                Text(exercise.name).font(.subheadline.weight(.semibold))
                if isPinned {
                    Image(systemName: "pin.fill").font(.caption).accessibilityLabel("Pinned")
                }
            }
            if MachineLoadType.applies(to: exercise.equipment, trackingType: exercise.trackingType),
               let latest = performances.last {
                Text(latest.exercise.machineLoadType?.rawValue ?? "Setup not recorded")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if let comparison = performances.periodComparison {
                let change = comparison.latest.change(from: comparison.earlier)
                Text(change.title).font(.headline)
                Text(change.detail).font(.caption)
                Text(comparison.latest.effortComparison(with: comparison.earlier))
                    .font(.caption).foregroundStyle(Color.liftMuted)
            } else {
                Text(performances.isEmpty ? "No working sets logged" : "Log another training day")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if let estimate = performances.last?.estimatedOneRepMaxKilograms {
                Text("Est. 1RM \(MeasurementFormatting.formatDisplayedWeight(estimate, unit: unit))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.liftMuted)
            }
        }
    }
}
