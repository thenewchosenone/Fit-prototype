import SwiftUI

enum TopLiftCardDestination: Identifiable {
    case submitted(LiftSubmission)
    case exerciseHistory(id: String, name: String)
    case totalStrength(PowerliftingBreakdown)

    var id: String {
        switch self {
        case .submitted(let lift): "submitted-\(lift.id)"
        case .exerciseHistory(let id, _): "history-\(id)"
        case .totalStrength: "total-strength"
        }
    }

    var title: String {
        switch self {
        case .submitted(let lift): lift.exerciseName
        case .exerciseHistory(_, let name): "\(name) history"
        case .totalStrength: "Total strength"
        }
    }
}

struct TopLiftCardDetailSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPrefill: LiftSubmissionPrefill?
    let destination: TopLiftCardDestination

    private var submittedLift: LiftSubmission? {
        guard case .submitted(let original) = destination else { return nil }
        let current = appState.lifts.first { $0.id == original.id && $0.userID == original.userID } ?? original
        if current.userID == appState.currentProfile.id || appState.competitionStore.isSupportedLeaderboardLift(current) {
            return current
        }
        return nil
    }

    private var title: String {
        if case .submitted = destination { return submittedLift?.exerciseName ?? "Lift details" }
        return destination.title
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    content
                        .padding(16)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
        }
        .sheet(item: $selectedPrefill) { prefill in
            SubmitLiftView(prefill: prefill)
                .environmentObject(appState)
                .presentationDetents([.large])
        }
    }

    @ViewBuilder
    private var content: some View {
        switch destination {
        case .submitted:
            if let submittedLift {
                submittedLiftDetails(submittedLift)
            } else {
                LiftEmptyState(title: "Lift unavailable", message: "This lift can’t be opened.")
            }
        case .exerciseHistory(let id, let name):
            exerciseLiftHistory(id: id, name: name)
        case .totalStrength(let breakdown):
            totalStrengthDetails(breakdown)
        }
    }

    private func submittedLiftDetails(_ lift: LiftSubmission) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LiftCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(MeasurementFormatting.recordedLiftSetText(
                        weight: lift.weight,
                        unit: lift.unit,
                        repetitions: lift.repetitions
                    ))
                    .font(LiftTypography.sectionTitle)
                    Text("Performed \(LiftTimeFormatter.shortDateTime(lift.performedAt))")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                    VerificationBadge(evidenceStatus: lift.resolvedEvidenceStatus)
                }
            }
            LiftCard {
                VStack(alignment: .leading, spacing: 10) {
                    detailRow(lift.isActualOneRepMax ? "Actual 1RM" : "Estimated 1RM", MeasurementFormatting.formatBodyweight(lift.estimatedOneRepMax, preferredUnit: appState.currentProfile.preferredUnit))
                    detailRow("Created", LiftTimeFormatter.shortDateTime(lift.createdAt))
                    detailRow("Equipment", lift.equipmentType.rawValue)
                    if !lift.variation.isEmpty { detailRow("Variation", lift.variation) }
                    detailRow("Visibility", lift.visibility.rawValue)
                    if !lift.caption.isEmpty { detailRow("Note", lift.caption) }
                }
            }
        }
    }

    private func exerciseLiftHistory(id: String, name: String) -> some View {
        let exerciseIDs = appState.trainingExerciseLibrary
            .filter { $0.rankingExerciseID == id || $0.id == id }
            .map(\.id)
        let entries = exerciseIDs.flatMap { exerciseID in
            let submissionExerciseID = MockData.exercises.first(where: { $0.id == exerciseID })?.id
                ?? appState.trainingExerciseLibrary.first(where: { $0.id == exerciseID })?.rankingExerciseID
                ?? id
            return appState.exerciseHistory(for: exerciseID).flatMap { history in
                history.sets.compactMap { workoutSet -> HistoricalLiftSet? in
                    guard let weight = workoutSet.weight, weight > 0,
                          let reps = workoutSet.reps, reps > 0,
                          let exercise = history.workout.exercises.first(where: { $0.id == workoutSet.prescriptionID }) else {
                        return nil
                    }
                    return HistoricalLiftSet(
                        workoutID: history.workout.id,
                        workoutName: history.workout.name,
                        exerciseName: exercise.exerciseName,
                        submissionExerciseID: submissionExerciseID,
                        workoutSet: workoutSet,
                        estimatedOneRepMaxKilograms: history.estimatedOneRepMaxKilograms(for: workoutSet)
                    )
                }
            }
        }
        .sorted { $0.workoutSet.performedAt > $1.workoutSet.performedAt }

        return VStack(alignment: .leading, spacing: 12) {

            if entries.isEmpty {
                LiftEmptyState(
                    title: "No past workout lifts found",
                    message: "You can start a new \(name.lowercased()) submission instead.",
                    symbolName: "dumbbell"
                )
            } else {
                let workoutIDs = entries.reduce(into: [UUID]()) { ids, entry in
                    if !ids.contains(entry.workoutID) { ids.append(entry.workoutID) }
                }
                ForEach(workoutIDs, id: \.self) { workoutID in
                    let sets = entries.filter { $0.workoutID == workoutID }.sorted { $0.workoutSet.setNumber < $1.workoutSet.setNumber }
                    LiftCard {
                        VStack(alignment: .leading, spacing: 12) {
                            if let first = sets.first {
                                Text(first.workoutName).font(.headline)
                                Text(LiftTimeFormatter.shortDateTime(first.workoutSet.performedAt)).font(.caption).foregroundStyle(Color.liftMuted)
                            }
                            ForEach(sets) { entry in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(entry.exerciseName) · Set \(entry.workoutSet.setNumber)").font(.subheadline.weight(.semibold))
                                    Text(MeasurementFormatting.normalizedLiftSetText(
                                        weightKilograms: MeasurementFormatting.normalizeToKilograms(entry.workoutSet.weight ?? 0, unit: entry.workoutSet.recordedUnit),
                                        preferredUnit: appState.currentProfile.preferredUnit,
                                        repetitions: entry.workoutSet.reps ?? 0,
                                        format: MeasurementFormatting.workoutLoadText
                                    )).monospacedDigit()
                                    if let estimated = entry.estimatedOneRepMaxKilograms {
                                        Text("Est. 1RM · \(MeasurementFormatting.formatDisplayedWeight(estimated, unit: appState.currentProfile.preferredUnit))").font(.caption).foregroundStyle(Color.liftMuted)
                                    }
                                    DisclosureGroup("Recorded values") {
                                        Text(MeasurementFormatting.recordedLiftSetText(weight: entry.workoutSet.weight ?? 0, unit: entry.workoutSet.recordedUnit, repetitions: entry.workoutSet.reps ?? 0, format: MeasurementFormatting.workoutLoadText))
                                    }.font(.caption)
                                    Button("Review submission") {
                                        selectedPrefill = LiftSubmissionPrefill(id: entry.workoutSet.id, exerciseID: entry.submissionExerciseID, weight: entry.workoutSet.weight, unit: entry.workoutSet.recordedUnit, repetitions: entry.workoutSet.reps, performedAt: entry.workoutSet.performedAt)
                                    }.frame(minHeight: 44)
                                    if entry.id != sets.last?.id { Divider() }
                                }
                            }
                        }
                    }
                }
            }

            Button("Submit a new \(name.lowercased()) lift") {
                selectedPrefill = LiftSubmissionPrefill(exerciseID: id)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.liftLime)
            .foregroundStyle(Color.liftOnAccent)
        }
    }

    private func totalStrengthDetails(_ breakdown: PowerliftingBreakdown) -> some View {
        let unit = appState.currentProfile.preferredUnit
        return VStack(alignment: .leading, spacing: 12) {
            LiftCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text(MeasurementFormatting.formatDisplayedWeight(breakdown.totalKilograms, unit: unit))
                        .font(.title2.weight(.bold))
                    Text("Sum of submitted one-rep-max squat, bench, and deadlift records.")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                }
            }
            LiftCard {
                VStack(alignment: .leading, spacing: 10) {
                    totalRow("Squat", kilograms: breakdown.squatKilograms, unit: unit)
                    totalRow("Bench", kilograms: breakdown.benchKilograms, unit: unit)
                    totalRow("Deadlift", kilograms: breakdown.deadliftKilograms, unit: unit)
                }
            }
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Color.liftMuted)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func totalRow(_ title: String, kilograms: Double?, unit: UnitSystem) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(kilograms.map { MeasurementFormatting.formatDisplayedWeight($0, unit: unit) } ?? "Not included")
                .foregroundStyle(kilograms == nil ? Color.liftMuted : Color.liftText)
                .monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
    }
}

private struct HistoricalLiftSet: Identifiable {
    let workoutID: UUID
    let workoutName: String
    let exerciseName: String
    let submissionExerciseID: String
    let workoutSet: WorkoutSetLog
    let estimatedOneRepMaxKilograms: Double?

    var id: UUID { workoutSet.id }
}

private extension ExerciseHistoryEntry {
    func estimatedOneRepMaxKilograms(for set: WorkoutSetLog) -> Double? {
        guard let weight = set.weight, let reps = set.reps else { return nil }
        let kilograms = set.recordedUnit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight)
        return RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps)
    }
}

struct RivalLiftComparisonView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    let profileID: UUID
    @State private var settings: SavedComparisonSettings?
    @State private var editingDates = false
    @State private var unitOverride: UnitSystem?
    let changeOpponent: () -> Void
    let remember: (SavedComparisonSettings, LiftComparisonGroup) -> Void
    let viewerIsFirst: Bool
    @State private var comparisons: [RivalLiftComparison] = []
    @State private var workoutSetsShared: Bool?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var requestID = UUID()
    @State private var loadedIdentity: String?
    @State private var authorizedProfile: UserProfile?
    @State private var selectedGroup: LiftComparisonGroup = .bench
    @State private var accessorySelections: [String: [String]] = [:]
    @State private var editingGroup: LiftComparisonGroup?
    @State private var showSharedOnly = false
    @State private var showEstimated = false
    @State private var selectedAccessory: RivalLiftComparison?
    @State private var bookmark: SavedComparisonBookmark?
    @State private var bookmarkError: String?
    @State private var isSavingBookmark = false

    init(profileID: UUID, settings: SavedComparisonSettings?, group: LiftComparisonGroup?, viewerIsFirst: Bool,
         changeOpponent: @escaping () -> Void, remember: @escaping (SavedComparisonSettings, LiftComparisonGroup) -> Void) {
        self.profileID = profileID
        self.remember = remember
        self.changeOpponent = changeOpponent
        _settings = State(initialValue: settings)
        self.viewerIsFirst = viewerIsFirst
        _selectedGroup = State(initialValue: group ?? settings.flatMap { LiftComparisonGroup(rawValue: $0.group) } ?? .sbd)
        _showEstimated = State(initialValue: settings?.metric == "estimated")
        _showSharedOnly = State(initialValue: settings?.supporting == "shared")
    }

    var body: some View {
        comparisonContent
        .onChange(of: comparisonSettings) { _, settings in remember(settings, selectedGroup) }
        .onChange(of: selectedGroup) { _, group in remember(comparisonSettings, group) }
        .sheet(isPresented: $editingDates) {
            ComparisonDates(draft: comparisonSettings) { settings = $0 }
        }
        .sheet(item: $editingGroup) { group in
            if loadedIdentity == comparisonIdentity, authorizedProfile != nil { accessoryEditor(group) }
        }
        .sheet(item: $selectedAccessory) { comparison in
            if loadedIdentity == comparisonIdentity, authorizedProfile != nil {
                NavigationStack {
                    AppBackground {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(comparison.ownLift.exerciseName).font(.headline)
                                setupDescription(comparison.ownLift)
                                comparisonDetails(comparison)
                            }
                            .padding(16)
                        }
                    }
                    .navigationTitle("Set details")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { selectedAccessory = nil }
                                .accessibilityIdentifier("comparison.details.done")
                        }
                    }
                }
            }
        }
        .task(id: comparisonIdentity) {
            editingGroup = nil
            selectedAccessory = nil
            accessorySelections = UserDefaults.standard.dictionary(forKey: accessoryPreferenceKey) as? [String: [String]] ?? [:]
            await load()
        }
    }

    private var comparisonContent: some View {
        AppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    matchupControls
                    if appState.isBlocked(profileID) {
                        LiftEmptyState(title: "Comparison unavailable", message: "Unblock this athlete to compare shared lifts.", symbolName: "hand.raised.slash")
                    } else if loadedIdentity != comparisonIdentity || (isLoading && comparisons.isEmpty) {
                        ProgressView("Loading shared lifts…").frame(maxWidth: .infinity)
                    } else if let loadError, comparisons.isEmpty {
                        LiftEmptyState(title: "Couldn't load comparison", message: loadError,
                                       actionTitle: "Retry", action: { Task { await load() } })
                    } else {
                        if let authorizedProfile {
                            bookmarkControls
                            MatchupDashboard(viewer: appState.currentProfile, opponent: authorizedProfile,
                                             viewerIsFirst: viewerIsFirst, matches: comparisons,
                                             catalog: appState.trainingExerciseLibrary, group: $selectedGroup,
                                             estimated: showEstimated, unit: displayUnit,
                                             changeOpponent: changeOpponent, showDetails: { selectedAccessory = $0 })
                            if selectedGroup.canBookmark {
                                groupSection(selectedGroup)
                            }
                            matchupHeader
                        }
                        if let loadError {
                            LiftEmptyState(title: "Couldn't refresh comparison", message: loadError,
                                           actionTitle: "Retry", action: { Task { await load() } }, compact: true)
                        }
                        if isLoading { ProgressView("Refreshing…") }
                    }
                }
                .padding(16)
            }
            .refreshable { await load() }
        }
        .navigationTitle("Compete")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var comparisonIdentity: String {
        "\(appState.remotePresentationGeneration).\(appState.competitionStore.playbackAccessGeneration).\(appState.currentProfile.id).\(profileID).\(appState.canPresentRemoteData).\(appState.isBlocked(profileID)).\(settings?.start ?? "").\(settings?.through ?? "")"
    }

    private var comparisonMetric: some View {
        Picker("Comparison metric", selection: $showEstimated) {
            Text("Recorded set").tag(false)
            Text("Est. 1RM").tag(true)
        }
    }

    private var comparisonName: String { authorizedProfile?.displayName ?? "" }

    private var displayUnit: UnitSystem {
        unitOverride ?? settings.map { $0.unit == "lb" ? UnitSystem.pounds : .kilograms } ?? appState.currentProfile.preferredUnit
    }

    private var comparisonSettings: SavedComparisonSettings {
        SavedComparisonSettings(
            start: settings?.start, through: settings?.through, unit: displayUnit.shortLabel,
            metric: showEstimated ? "estimated" : "recorded", group: selectedGroup.canBookmark ? selectedGroup.rawValue : "sbd",
            supporting: showSharedOnly ? "shared" : "all", viewerSlot: viewerIsFirst ? "left" : "right"
        )
    }

    private var rangeTitle: String {
        switch (settings?.start, settings?.through) {
        case let (start?, end?): start == end ? start : "\(start) – \(end)"
        case let (start?, nil): "From \(start)"
        case let (nil, end?): "Through \(end)"
        default: "All time"
        }
    }

    private var matchupControls: some View {
        VStack(spacing: 6) {
            (dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
                Button { editingDates = true } label: {
                    Label(rangeTitle, systemImage: "calendar")
                        .multilineTextAlignment(.leading)
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("comparison.dates")
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Picker("Display units", selection: Binding(get: { displayUnit }, set: { unitOverride = $0 })) {
                    Text("lb").tag(UnitSystem.pounds)
                    Text("kg").tag(UnitSystem.kilograms)
                }
                .pickerStyle(.menu).frame(minHeight: 44)
                .accessibilityIdentifier("comparison.units")
                Button { Task { await load() } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }
                .disabled(isLoading)
                .accessibilityLabel("Refresh comparison")
                .accessibilityIdentifier("comparison.refresh")
            }
            .font(.subheadline.weight(.medium))
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    comparisonMetric.pickerStyle(.menu).frame(minHeight: 44)
                } else {
                    comparisonMetric.pickerStyle(.segmented)
                }
            }
            .accessibilityIdentifier("comparison.metric")
        }
    }

    private func comparisonLoad(_ lift: LiftSubmission) -> Double {
        showEstimated ? RivalLiftComparison.oneRepMaxKilograms(lift) : lift.normalizedWeightKilograms
    }

    private func comparisonValue(_ lift: LiftSubmission) -> String {
        let load = weight(comparisonLoad(lift))
        return showEstimated ? load : "\(load) × \(lift.repetitions)"
    }

    private var accessoryPreferenceKey: String {
        "liftrank.comparison.accessories.\(appState.currentProfile.id.uuidString)"
    }

    private func accessoryIDs(_ group: LiftComparisonGroup) -> [String] {
        accessorySelections[group.rawValue] ?? group.suggestedAccessories
    }

    private func saveAccessories(_ ids: [String], for group: LiftComparisonGroup) {
        accessorySelections[group.rawValue] = ids
        UserDefaults.standard.set(accessorySelections, forKey: accessoryPreferenceKey)
    }

    private func exerciseName(_ id: String) -> String {
        appState.trainingExerciseLibrary.first { $0.id == id }?.name ?? id
    }

    private func accessoryMatches(_ id: String) -> [RivalLiftComparison] {
        comparisons.filter { comparison in
            RivalLiftComparison.exerciseKey(comparison.ownLift.exerciseID) == RivalLiftComparison.exerciseKey(id)
        }
    }

    private var accessoryFilter: some View {
        Menu {
            Button { showSharedOnly = false } label: {
                Label("All selected", systemImage: showSharedOnly ? "line.3.horizontal" : "checkmark")
            }
            .accessibilityIdentifier("comparison.filter.all")
            Button { showSharedOnly = true } label: {
                Label("Shared matches", systemImage: showSharedOnly ? "checkmark" : "person.2")
            }
            .accessibilityIdentifier("comparison.filter.shared")
        } label: {
            Label(showSharedOnly ? "Shared matches" : "All selected", systemImage: "line.3.horizontal.decrease")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget, alignment: .leading)
        }
        .accessibilityLabel("Filter accessories, \(showSharedOnly ? "Shared matches" : "All selected")")
        .accessibilityIdentifier("comparison.accessoryFilter")
    }

    private func groupSection(_ group: LiftComparisonGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !accessoryIDs(group).isEmpty { accessoryFilter }
            (dynamicTypeSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
             : AnyLayout(HStackLayout(spacing: 12))) {
                Text(accessoryIDs(group).isEmpty ? "Supporting exercises" : "Supporting exercises (\(accessoryIDs(group).count))")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("comparison.supporting.\(group.rawValue)")
                Button("Customize") {
                    editingGroup = group
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: LiftDesign.minimumTouchTarget)
                .accessibilityIdentifier("comparison.customize.\(group.rawValue)")
            }
            if !accessoryIDs(group).isEmpty {
                Text("\(accessoryIDs(group).filter { !accessoryMatches($0).isEmpty }.count) of \(accessoryIDs(group).count) selected exercises have shared matches.")
                .font(.caption2).foregroundStyle(Color.liftMuted)
            }
            VStack(spacing: 0) {
                ForEach(accessoryIDs(group).filter { !showSharedOnly || !accessoryMatches($0).isEmpty }, id: \.self) { id in
                    let matches = accessoryMatches(id)
                    if matches.isEmpty {
                        missingComparison(exerciseName(id))
                    } else {
                        ForEach(matches) { tableRow($0) }
                    }
                    Divider()
                }
            }
            .background(Color.liftCard, in: RoundedRectangle(cornerRadius: 12))
            if showSharedOnly && !accessoryIDs(group).isEmpty && accessoryIDs(group).allSatisfy({ accessoryMatches($0).isEmpty }) {
                Text("None of these accessories have shared set matches yet.")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
                Button("Show all selected accessories") { showSharedOnly = false }
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
            }
        }
        .tint(Color.liftAccentText)
    }

    private func missingComparison(_ name: String) -> some View {
        (dynamicTypeSize.isAccessibilitySize
         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
         : AnyLayout(HStackLayout(spacing: 12))) {
            Text(name).font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("No shared match").font(.caption).foregroundStyle(Color.liftMuted)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
    }

    private func tableRow(_ comparison: RivalLiftComparison) -> some View {
        let first = viewerIsFirst ? comparison.ownLift : comparison.rivalLift
        let second = viewerIsFirst ? comparison.rivalLift : comparison.ownLift
        let firstName = viewerIsFirst ? "You" : comparisonName
        let secondName = viewerIsFirst ? comparisonName : "You"
        return VStack(spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                HStack {
                    tableExercise(comparison)
                    tableInfo(comparison)
                }
                tableValue(first, name: firstName, color: .liftAccentText)
                tableValue(second, name: secondName, color: .matchupRival)
            } else {
                HStack(alignment: .center, spacing: 8) {
                    tableExercise(comparison)
                    tableValue(first, name: firstName, color: .liftAccentText).frame(width: 85)
                    tableValue(second, name: secondName, color: .matchupRival).frame(width: 85)
                    tableInfo(comparison)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comparison.accessory.\(comparison.ownLift.exerciseID)")
    }

    private func tableExercise(_ comparison: RivalLiftComparison) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(comparison.ownLift.exerciseName).font(.caption.weight(.semibold))
            if comparison.ownLift.weightPerHand == true {
                Text("Per hand").font(.caption2).foregroundStyle(Color.liftMuted)
            } else if comparison.ownLift.variation != "Competition" {
                Text(comparison.ownLift.variation).font(.caption2).foregroundStyle(Color.liftMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tableInfo(_ comparison: RivalLiftComparison) -> some View {
        Button { selectedAccessory = comparison } label: {
            Image(systemName: "info.circle")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.liftAccentText)
        .accessibilityLabel("Set details for \(comparison.ownLift.exerciseName)")
        .accessibilityIdentifier("comparison.accessoryDetails.\(comparison.ownLift.exerciseID)")
    }

    private func tableValue(_ lift: LiftSubmission, name: String, color: Color) -> some View {
        let displayValue = comparisonValue(lift)
        let date = lift.performedAt.formatted(date: .abbreviated, time: .omitted)
        return VStack(spacing: 3) {
            if dynamicTypeSize.isAccessibilitySize { Text(name).font(.caption.weight(.semibold)) }
            Text(displayValue)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(colorScheme == .dark ? color : .primary)
            Text(date).font(.caption2).foregroundStyle(Color.liftMuted)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(showEstimated ? "Estimated 1RM" : "Recorded set"), \(displayValue), \(date)")
    }

    private func accessoryEditor(_ group: LiftComparisonGroup) -> some View {
        RivalComparisonAccessoryEditor(
            group: group,
            exercises: appState.trainingExerciseLibrary,
            comparisons: comparisons,
            selectedIDs: Binding(get: { accessoryIDs(group) }, set: { saveAccessories($0, for: group) })
        )
    }

    @ViewBuilder private var bookmarkControls: some View {
        if !appState.isDemoMode {
            if !selectedGroup.canBookmark {
                Text("This filter is view-only. Choose Big 3 or an individual lift to save a comparison.")
                    .font(.caption).foregroundStyle(Color.liftTextSecondary)
            } else if let bookmark {
                Button(bookmark.bookmark == nil ? "Save comparison" : "Update Saved", systemImage: "bookmark") {
                    Task { await saveBookmark(revision: bookmark.revision) }
                }
                .frame(minHeight: 44)
                .disabled(isSavingBookmark)
                .accessibilityIdentifier("compete.saveComparison")
            }
            if let bookmarkError {
                Text(bookmarkError).font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private var matchupHeader: some View {
        VStack(spacing: 6) {
            if workoutSetsShared == false {
                Text("Workout sets are private. Only public lift submissions are compared.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            Text(appState.isDemoMode ? "Illustrative demo records · logged workouts aren't included" : "Public submissions and opted-in workout sets")
                .font(.caption2).foregroundStyle(Color.liftMuted)
            DisclosureGroup("About this comparison") {
                Text("Each exercise uses the permitted set with the highest 1RM estimate. Recorded set shows its actual weight and reps; sets of 2–10 reps use estimated 1RM. The score counts lifts led. Totals add matched loads by setup, separate from verified rankings and workout volume. Percentages show your difference relative to your opponent. Tape bars share the same scale. Only matching recorded setups are compared. Older submissions without setup and machines without a loading type are excluded. Machine weights can differ between models. Workout-set sharing is separate from workout stats. Manage it in Settings → Privacy → Share workout sets for comparisons. This comparison does not forecast compound-lift gains.")
                if appState.isDemoMode {
                    Text("Accessory records and equipment labels in this demo are illustrative.")
                }
            }
            .font(.caption).foregroundStyle(Color.liftMuted).tint(Color.liftMuted)
        }
    }

    private func setupDescription(_ lift: LiftSubmission) -> some View {
        Text([lift.comparisonSource == "Shared workout set" ? "" : lift.equipmentType.rawValue,
              lift.variation, lift.weightPerHand == true ? "Per hand" : "", lift.comparisonSource ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption).foregroundStyle(Color.liftMuted)
    }

    private func comparisonDetails(_ comparison: RivalLiftComparison) -> some View {
        (dynamicTypeSize.isAccessibilitySize
         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
         : AnyLayout(HStackLayout(alignment: .top, spacing: 16))) {
            result(viewerIsFirst ? comparison.ownLift : comparison.rivalLift, name: viewerIsFirst ? "You" : comparisonName)
            result(viewerIsFirst ? comparison.rivalLift : comparison.ownLift, name: viewerIsFirst ? comparisonName : "You")
        }
        .padding(.top, 12)
    }

    private func result(_ lift: LiftSubmission, name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline.weight(.semibold))
            Text("\(lift.repetitions > 1 ? "Estimated 1RM" : lift.isActualOneRepMax ? "Actual 1RM" : "Single-rep result"): \(weight(RivalLiftComparison.oneRepMaxKilograms(lift)))")
                .font(.caption).foregroundStyle(Color.liftMuted)
            Text("\(weight(lift.normalizedWeightKilograms)) × \(lift.repetitions)")
                .font(.subheadline)
            Text(lift.performedAt.ISO8601Format(.iso8601.year().month().day()) + " UTC")
                .font(.caption).foregroundStyle(Color.liftTextSecondary)
            if lift.comparisonSource == "Shared workout set" {
                Text("Shared workout set").font(.caption).foregroundStyle(Color.liftMuted)
            } else {
                VerificationBadge(evidenceStatus: lift.resolvedEvidenceStatus)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func weight(_ kilograms: Double) -> String {
        MeasurementFormatting.formatDisplayedWeight(kilograms, unit: displayUnit) {
            $0.formatted(.number.precision(.fractionLength(0...1)))
        }
    }

    @MainActor
    private func load() async {
        let viewerID = appState.currentProfile.id
        let identity = comparisonIdentity
        let request = UUID()
        requestID = request
        comparisons = []
        workoutSetsShared = nil
        authorizedProfile = nil
        loadedIdentity = identity
        isLoading = true
        loadError = nil
        bookmark = nil
        bookmarkError = nil
        defer { if requestID == request { isLoading = false } }
        guard appState.canPresentRemoteData, !appState.isBlocked(profileID) else {
            loadError = "Check account access to load shared lifts."
            return
        }
        do {
            let current = try await appState.profileStore.publicProfile(userID: profileID)
            guard requestID == request, comparisonIdentity == identity, appState.currentProfile.id == viewerID,
                  !Task.isCancelled else { return }
            guard let current else { throw LiftRankServiceError.permissionDenied }
            let loaded = try await appState.competitionStore.compareLifts(
                with: current, viewerIsFirst: viewerIsFirst, settings: settings
            )
            guard requestID == request, comparisonIdentity == identity, appState.currentProfile.id == viewerID,
                  !Task.isCancelled else { return }
            authorizedProfile = current
            comparisons = loaded.comparisons
            workoutSetsShared = loaded.workoutSetsShared
            if !appState.isDemoMode {
                let bookmark = try? await appState.serviceContainer.lifts.savedComparison(viewerID: viewerID, targetID: profileID)
                guard requestID == request, comparisonIdentity == identity, !Task.isCancelled else { return }
                self.bookmark = bookmark
                if bookmark == nil { bookmarkError = "Saving comparisons is currently unavailable." }
            }
        } catch {
            guard requestID == request, comparisonIdentity == identity, appState.currentProfile.id == viewerID,
                  !Task.isCancelled else { return }
            if let serviceError = error as? LiftRankServiceError,
               serviceError == .permissionDenied || serviceError == .sessionExpired {
                comparisons = []
            }
            loadError = (error as? LiftRankServiceError) == .permissionDenied
                ? "This profile is private or unavailable." : appState.userMessage(error)
        }
    }

    private func saveBookmark(revision: String) async {
        let identity = comparisonIdentity
        let viewerID = appState.currentProfile.id
        guard selectedGroup.canBookmark, loadedIdentity == identity, bookmark?.revision == revision, !isSavingBookmark,
              authorizedProfile?.id == profileID, appState.canPresentRemoteData, !appState.isBlocked(profileID) else { return }
        isSavingBookmark = true
        bookmarkError = nil
        defer { isSavingBookmark = false }
        let update = comparisonSettings
        let service = appState.serviceContainer.lifts
        var mutationError: Error?
        do { try await service.updateSavedComparison(viewerID: viewerID, targetID: profileID, revision: revision, settings: update) }
        catch { mutationError = error }
        guard comparisonIdentity == identity, !Task.isCancelled else { return }
        let fresh = try? await service.savedComparison(viewerID: viewerID, targetID: profileID)
        guard comparisonIdentity == identity, !Task.isCancelled else { return }
        bookmark = fresh
        if fresh?.bookmark?.settings == update {
            bookmarkError = "Comparison saved."
        } else if let mutationError {
            bookmarkError = appState.userMessage(mutationError)
        } else {
            bookmarkError = "Couldn’t confirm the saved comparison. Refresh before trying again."
        }
    }
}

private struct RivalComparisonAccessoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let group: LiftComparisonGroup
    let exercises: [TrainingExerciseCatalogItem]
    let comparisons: [RivalLiftComparison]
    @Binding var selectedIDs: [String]
    @State private var searchText = ""
    @State private var sharedOnly = false
    @State private var searchPresented = false

    private var matchedIDs: Set<String> {
        Set(comparisons.map { RivalLiftComparison.exerciseKey($0.ownLift.exerciseID) })
    }

    private var availableExercises: [TrainingExerciseCatalogItem] {
        let matched = matchedIDs
        return exercises.filter { exercise in
            !selectedIDs.contains(where: { RivalLiftComparison.exerciseKey($0) == RivalLiftComparison.exerciseKey(exercise.id) }) &&
            !group.movements.contains(where: { $0 == CompetitiveMovement.resolve(exerciseID: exercise.id) }) &&
            exercise.trackingType == "Weight + Reps" &&
            (searchText.isEmpty || exercise.matchesSearch(searchText)) &&
            (!sharedOnly || matched.contains(RivalLiftComparison.exerciseKey(exercise.id)))
        }.sorted {
            matched.contains(RivalLiftComparison.exerciseKey($0.id)) &&
                !matched.contains(RivalLiftComparison.exerciseKey($1.id))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Toggle("Only show shared matches to add", isOn: $sharedOnly)
                    .padding(.horizontal, 16)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .accessibilityIdentifier("comparison.editor.sharedOnly")
                List {
                    Section("Your accessories · drag to reorder") {
                        ForEach(selectedIDs, id: \.self) { id in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(exercises.first { $0.id == id }?.name ?? id)
                                Text(matchedIDs.contains(RivalLiftComparison.exerciseKey(id)) ? "Both lifters have shared data" : "No shared match")
                                    .font(.caption).foregroundStyle(Color.liftMuted)
                            }
                        }
                        .onDelete { selectedIDs.remove(atOffsets: $0) }
                        .onMove { selectedIDs.move(fromOffsets: $0, toOffset: $1) }
                    }
                    Section {
                        Button("Restore suggested accessories") { selectedIDs = group.suggestedAccessories }
                    }
                    Section("Add an exercise") {
                        if availableExercises.isEmpty {
                            Text(sharedOnly ? "No additional shared exercises match this search." : "No additional exercises match this search.")
                                .foregroundStyle(Color.liftMuted)
                        }
                        ForEach(availableExercises) { exercise in
                            Button {
                                selectedIDs.append(exercise.id)
                                searchPresented = false
                                searchText = ""
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(exercise.name, systemImage: "plus.circle")
                                    Text(matchedIDs.contains(RivalLiftComparison.exerciseKey(exercise.id)) ? "Both lifters have shared data" : "No shared match")
                                        .font(.caption).foregroundStyle(Color.liftMuted)
                                }
                            }
                            .accessibilityLabel(exercise.name)
                            .accessibilityValue(matchedIDs.contains(RivalLiftComparison.exerciseKey(exercise.id)) ? "Both lifters have shared data" : "No shared match")
                            .deleteDisabled(true)
                            .moveDisabled(true)
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .searchable(text: $searchText, isPresented: $searchPresented, prompt: "Find an accessory")
            .navigationTitle("\(group.title) accessories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
