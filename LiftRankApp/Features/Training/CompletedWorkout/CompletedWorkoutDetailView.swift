import SwiftUI

struct CompletedWorkoutDetailView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let workout: CompletedWorkout
    let isPresentedModally: Bool
    @Binding var focusedSetID: UUID?
    @State private var showingDeleteConfirmation = false
    @State private var showingSaveRoutinePrompt = false
    @State private var routineName = ""
    @State private var editingWorkout: CompletedWorkout?
    @State private var showingRoutineSaveError = false
    @State private var showingRepeatChoice = false
    @State private var opensWorkoutAfterRepeat = false
    @State private var showingRepeatedWorkout = false
    @State private var expandedExerciseIDs: Set<UUID> = []

    init(workout: CompletedWorkout, focusedSetID: Binding<UUID?> = .constant(nil), isPresentedModally: Bool = true) {
        self.workout = workout
        self.isPresentedModally = isPresentedModally
        self._focusedSetID = focusedSetID
    }

    @ViewBuilder
    var body: some View {
        if isPresentedModally {
            NavigationStack { detailContent }
        } else {
            detailContent
        }
    }

    private var detailContent: some View {
        let presentation = appState.completedWorkoutPresentation(for: workout)
        let displayedWorkout = presentation.workout
        let exercises = presentation.exercises
        let completedSetsByExercise = presentation.completedSetsByExercise
        let trackingKinds = presentation.trackingKinds
        return AppBackground {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            workoutOverview(displayedWorkout)
                            if appState.canPresentRemoteData && !appState.isDemoMode,
                               appState.completedWorkouts.contains(where: { $0.id == displayedWorkout.id }) {
                                WorkoutSharingEditor(
                                    workoutID: displayedWorkout.id, name: displayedWorkout.name,
                                    ownerID: appState.currentProfile.id, generation: appState.remotePresentationGeneration
                                )
                                .id("\(displayedWorkout.id).\(appState.currentProfile.id).\(appState.remotePresentationGeneration)")
                            }
                            PrimaryButton(title: "Repeat workout", symbolName: "arrow.clockwise") {
                                showingRepeatChoice = true
                            }
                            .disabled(appState.activeWorkout != nil)

                            WorkoutTrainingResultView(workout: displayedWorkout, compactHistory: true)

                            if !completedSetsByExercise.isEmpty {
                                Text("Exercises")
                                    .font(LiftTypography.cardTitle)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(exercises) { exercise in
                                    if let sets = completedSetsByExercise[exercise.id], !sets.isEmpty {
                                        exerciseCard(
                                            exercise, sets: sets,
                                            trackingKind: exercise.trackingType.map(ExerciseTrackingKind.init)
                                                ?? trackingKinds[exercise.exerciseID] ?? .weightReps,
                                            isPlanned: displayedWorkout.source == .planned
                                        )
                                    }
                                }
                            }

                            if !displayedWorkout.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Notes")
                                        .font(LiftTypography.cardTitle)
                                    Text(displayedWorkout.notes)
                                        .font(.subheadline)
                                        .foregroundStyle(Color.liftMuted)
                                }
                                .padding(14)
                                .liftSurface()
                            }

                            if !displayedWorkout.linkedSubmissionIDs.isEmpty {
                                Label("\(displayedWorkout.linkedSubmissionIDs.count) linked public lift \(displayedWorkout.linkedSubmissionIDs.count == 1 ? "submission" : "submissions"). Deleting this workout keeps linked submissions public.", systemImage: "link")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.liftMuted)
                                    .padding(14)
                                    .liftSurface()
                            }
                        }
                        .padding(16)
                    }
                    .scrollIndicators(.hidden)
                    .task(id: focusedSetID) {
                        guard let focusedSetID,
                              let exerciseID = completedSetsByExercise.first(where: {
                                  $0.value.contains { $0.id == focusedSetID }
                              })?.key else { return }
                        expandedExerciseIDs.insert(exerciseID)
                        do {
                            try await Task.sleep(for: .milliseconds(250))
                        } catch {
                            return
                        }
                        withAnimation(reduceMotion ? nil : .snappy) {
                            scrollProxy.scrollTo(focusedSetID, anchor: .center)
                        }
                    }
                }
            }
            .navigationTitle("Workout details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Save as routine", systemImage: "bookmark") {
                            guard appState.saveWorkoutAsRoutine(displayedWorkout) else {
                                showingRoutineSaveError = true
                                return
                            }
                            dismiss()
                            appState.trainingTrackerStartOnProgress = false
                            appState.requestedTrackerSegment = "Plans"
                            appState.selectedTab = 2
                        }
                        Button("Edit workout", systemImage: "pencil") { editingWorkout = displayedWorkout }
                        Button("Delete workout", systemImage: "trash", role: .destructive) { showingDeleteConfirmation = true }
                    }
                    .accessibilityLabel("More workout actions")
                }
                if isPresentedModally {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                    }
                }
            }
            .alert("Save as routine?", isPresented: $showingSaveRoutinePrompt) {
                TextField("Routine name", text: $routineName)
                Button("Save Routine") {
                    _ = appState.saveWorkoutAsRoutine(displayedWorkout, name: routineName)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Choose a name for this workout routine.")
            }
            .confirmationDialog("Delete this workout from history?", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
                Button("Delete workout", role: .destructive) {
                    appState.deleteCompletedWorkout(displayedWorkout)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the workout from your history. Any linked public lift submissions stay public.")
            }
            .alert("Couldn’t save routine", isPresented: $showingRoutineSaveError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The routine couldn’t be created. Please try again.")
            }
            .sheet(isPresented: $showingRepeatChoice, onDismiss: {
                if opensWorkoutAfterRepeat {
                    opensWorkoutAfterRepeat = false
                    showingRepeatedWorkout = true
                }
            }) {
                let session = appState.workoutSessions.first { $0.id == displayedWorkout.sourceSessionID }
                WorkoutRepeatChoiceView(workout: displayedWorkout, session: session, savedChoiceTitle: "Repeat this workout") { choice in
                    let started: Bool
                    switch choice {
                    case .plan:
                        guard let session else { return }
                        started = appState.startWorkout(session)
                    case .saved:
                        started = appState.repeatWorkout(displayedWorkout)
                    }
                    if started {
                        opensWorkoutAfterRepeat = true
                        showingRepeatChoice = false
                    }
                }
            }
            .fullScreenCover(isPresented: $showingRepeatedWorkout) {
                WorkoutSessionRunView().environmentObject(appState)
            }
            .sheet(item: $editingWorkout) { workout in
                CompletedWorkoutEditView(workout: workout) { updated in
                    appState.updateCompletedWorkout(updated)
                    editingWorkout = nil
                }
            }
    }

    private func workoutOverview(_ workout: CompletedWorkout) -> some View {
        let unit = appState.currentProfile.preferredUnit
        let volume = workout.totalVolume(in: unit, catalog: appState.trainingExerciseLibrary)
        let volumeText = MeasurementFormatting.formatRecordedWeight(volume, unit: unit) { Int($0.rounded()).formatted() }
        return VStack(alignment: .leading, spacing: 10) {
            Text(workout.name)
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(LiftTimeFormatter.shortDateTime(workout.completedAt))
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)
            (dynamicTypeSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
             : AnyLayout(HStackLayout(alignment: .top, spacing: 8))) {
                detailMetric("Duration", MeasurementFormatting.shortDurationText(workout.duration))
                detailMetric("Working sets", workout.completedWorkingSets.count.formatted())
                detailMetric("Volume", volumeText)
            }
            if let effort = WorkoutTrainingResultView.effortLabel(workout.effort) {
                Text("Effort: \(effort)")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
        }
        .padding(14)
        .liftSurface()
    }

    private func detailMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Color.liftMuted)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func exerciseCard(
        _ exercise: WorkoutExerciseSnapshot, sets: [WorkoutSetLog], trackingKind: ExerciseTrackingKind, isPlanned: Bool
    ) -> some View {
        let expanded = expandedExerciseIDs.contains(exercise.id)
        let workingSets = sets.filter { !$0.isWarmup }
        let workingCount = workingSets.count
        let warmupCount = sets.count - workingCount
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if expanded {
                    expandedExerciseIDs.remove(exercise.id)
                } else {
                    expandedExerciseIDs.insert(exercise.id)
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(exercise.exerciseName)
                            .font(LiftTypography.cardTitle)
                            .foregroundStyle(Color.liftText)
                        Text("\(workingCount) working \(workingCount == 1 ? "set" : "sets")"
                             + (warmupCount > 0 ? " · \(warmupCount) warm-up\(warmupCount == 1 ? "" : "s")" : ""))
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftMuted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: LiftDesign.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("workout.detail.exercise.\(exercise.id.uuidString)")

            if expanded {
                let muscleProfile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                    name: exercise.exerciseName, bodyPart: exercise.bodyPart
                )
                Divider().overlay(Color.liftOverlay)
                HStack(spacing: 10) {
                    ExerciseMuscleMap(profile: muscleProfile, displayStyle: .compact)
                        .frame(width: 46, height: 46)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        if let setup = exercise.machineLoadType {
                            Text(setup.rawValue)
                        } else if MachineLoadType.applies(to: exercise.equipment, trackingType: trackingKind.rawValue) {
                            Text("Machine setup not recorded")
                        }
                        Text(muscleProfile.primaryDescription)
                    }
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                }
                if !workingSets.isEmpty {
                    WorkoutTrainingResultView.planReference(
                        exercise, sets: workingSets, trackingKind: trackingKind,
                        includeLoggedCount: false, isPlanned: isPlanned || exercise.sourcePrescriptionID != nil
                    )
                }
                ForEach(sets) { set in
                    setRow(set, trackingKind: trackingKind)
                    if set.id != sets.last?.id {
                        Divider().overlay(Color.liftOverlay)
                    }
                }
            }
        }
        .padding(14)
        .liftSurface()
    }

    private func setRow(_ set: WorkoutSetLog, trackingKind: ExerciseTrackingKind) -> some View {
        (dynamicTypeSize.isAccessibilitySize
         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
         : AnyLayout(HStackLayout(spacing: 8))) {
            Text(set.isWarmup ? "Warm-up \(set.setNumber)" : "Set \(set.setNumber)")
                .foregroundStyle(set.isWarmup ? Color.liftGold : Color.liftMuted)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            Text(MeasurementFormatting.workoutSetText(
                set: set, trackingKind: trackingKind, preferredUnit: appState.currentProfile.preferredUnit,
                format: { $0.formatted(.number.precision(.fractionLength(0...1))) }
            ))
            .font(.subheadline.weight(.bold).monospacedDigit())
            if let rpe = set.rpe {
                Text("RPE \(rpe)")
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftAccentText)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(set.id == focusedSetID ? Color.liftGreen.opacity(0.18) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .id(set.id)
        .accessibilityIdentifier(
            set.id == focusedSetID ? "workout.detail.focusedSet" : "workout.detail.set.\(set.id.uuidString)"
        )
    }
}

struct WorkoutTrainingResultView: View {
    @EnvironmentObject private var appState: AppState
    let workout: CompletedWorkout
    var compactHistory = false

    var body: some View {
        let unit = appState.currentProfile.preferredUnit
        VStack(alignment: .leading, spacing: 12) {
            Text(compactHistory ? "What changed" : "Training result")
                .font(LiftTypography.cardTitle)
                .accessibilityAddTraits(.isHeader)
            if !compactHistory {
                LabeledContent("Workout effort", value: Self.effortLabel(workout.effort) ?? "Not recorded")
            }
            if let previous = appState.trainingProgressStore.previousComparableWorkout(before: workout) {
                let delta = workout.totalVolume(in: unit, catalog: appState.trainingExerciseLibrary)
                    - previous.totalVolume(in: unit, catalog: appState.trainingExerciseLibrary)
                let comparison = WorkoutComparison(
                    exercises: workout.exercises, sets: workout.sets,
                    previous: previous, catalog: appState.trainingExerciseLibrary
                )
                let date = previous.completedAt.formatted(date: .abbreviated, time: .omitted)
                if compactHistory {
                    let displayedDelta = Int(delta.rounded())
                    Text("Compared with \(date)").font(.subheadline.weight(.semibold))
                    Text("Session volume \(displayedDelta > 0 ? "+" : "")\(displayedDelta.formatted()) \(unit.shortLabel) · Working sets \(previous.completedWorkingSets.count) → \(workout.completedWorkingSets.count)")
                        .font(.subheadline)
                    Text("Session totals include all work.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    Text("\(comparison.matchedCount) of \(comparison.entries.count) exercises compared")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    if comparison.matchedCount < comparison.entries.count || !comparison.previousOnly.isEmpty {
                        Text("Exercise comparison uses matching exercises and recorded machine setups.")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    DisclosureGroup("Exercise comparison") {
                        comparisonDetails(comparison, unit: unit)
                            .padding(.top, 8)
                    }
                    .font(.subheadline.weight(.semibold))
                    .tint(Color.liftAccentText)
                } else {
                    Text("Since \(date): \(delta >= 0 ? "+" : "")\(Int(delta.rounded()).formatted()) \(unit.shortLabel) volume · \(workout.completedWorkingSets.count) vs \(previous.completedWorkingSets.count) sets")
                        .font(.subheadline)
                    comparisonDetails(comparison, unit: unit)
                }
            } else {
                Text("No previous matching session to compare yet. Volume is weight × reps.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if !compactHistory {
                ForEach(workout.exercises.sorted { $0.order < $1.order }) { exercise in
                    let sets = workout.completedWorkingSets.filter { $0.prescriptionID == exercise.id }
                    if !sets.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(exercise.exerciseName).font(.subheadline.weight(.semibold))
                            Self.planReference(
                                exercise, sets: sets,
                                trackingKind: ExerciseTrackingKind(exercise.trackingType ?? "Weight + Reps")
                            )
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .liftSurface()
        .accessibilityIdentifier("workout.trainingResult")
    }

    private func comparisonDetails(_ comparison: WorkoutComparison, unit: UnitSystem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session totals include all work. Volume is weight × reps; more volume alone does not mean better performance.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            WorkoutComparisonDetailsView(comparison: comparison, unit: unit)
        }
    }

    fileprivate static func effortLabel(_ effort: Int) -> String? {
        guard (1...5).contains(effort) else { return nil }
        return "\(effort)/5 · \(["Easy", "Light", "Solid", "Hard", "Max"][effort - 1])"
    }

    @ViewBuilder
    fileprivate static func planReference(
        _ exercise: WorkoutExerciseSnapshot, sets: [WorkoutSetLog], trackingKind: ExerciseTrackingKind,
        includeLoggedCount: Bool = true, isPlanned: Bool = true
    ) -> some View {
        let target = "\(exercise.targetSets) sets · Target \(exercise.targetReps) \(trackingKind.usesDuration ? "sec" : "reps")"
        let reference = isPlanned ? "Plan reference" : "Exercise target"
        Text((includeLoggedCount ? "\(sets.count) working sets logged · " : "") + "\(reference): \(target)")
            .font(.caption)
            .foregroundStyle(Color.liftMuted)
        if let minimum = exercise.targetReps.split(separator: "-").first.flatMap({ Int($0) }) {
            Text("\(trackingKind.usesDuration ? "Duration" : "Rep") minimum reached: \(sets.filter { ($0.reps ?? 0) >= minimum }.count)/\(sets.count) logged sets")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
        }
    }
}

private struct CompletedWorkoutEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CompletedWorkout
    private let originalDraft: CompletedWorkout
    @State private var notes: String
    private let original: CompletedWorkout
    @State private var confirmingDiscard = false
    private var hasDraftChanges: Bool { draft != original || notes != original.notes }
    let onSave: (CompletedWorkout) -> Void

    init(workout: CompletedWorkout, onSave: @escaping (CompletedWorkout) -> Void) {
        var normalizedWorkout = workout
        normalizedWorkout.sets = workout.sets.map { set in
            var normalized = set
            if let weight = set.weight {
                normalized.weight = MeasurementFormatting.convert(weight, from: set.recordedUnit, to: workout.unit)
            }
            normalized.recordedUnit = workout.unit
            return normalized
        }
        original = normalizedWorkout
        _draft = State(initialValue: normalizedWorkout)
        originalDraft = normalizedWorkout
        _notes = State(initialValue: workout.notes)
        self.onSave = onSave
    }

    var body: some View {
        let sortedExercises = sortedExercises
        let setsByExercise = Dictionary(grouping: draft.sets, by: \.prescriptionID)
            .mapValues { $0.sorted { $0.setNumber < $1.setNumber } }
        return NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        detailsSection

                        ForEach(sortedExercises) { exercise in
                            exerciseSection(exercise, exerciseSets: setsByExercise[exercise.id] ?? [])
                        }
                    }
                    .padding(16)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("Edit workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasDraftChanges { confirmingDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard canSave else { return }
                        var updated = draft
                        updated.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.completedAt = max(updated.completedAt, updated.startedAt)
                        updated.duration = updated.completedAt.timeIntervalSince(updated.startedAt)
                        updated.sets = normalizedSets(for: updated)
                        updated.exercises = normalizedExercises(for: updated)
                        onSave(updated)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("Discard workout edits?", isPresented: $confirmingDiscard) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing") {}
            } message: {
                Text("Your unsaved workout changes will be lost.")
            }
        }
        .interactiveDismissDisabled(hasDraftChanges)
        .alert("Discard changes?", isPresented: $confirmingDiscard) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
    }

    private var sortedExercises: [WorkoutExerciseSnapshot] {
        draft.exercises.sorted { $0.order < $1.order }
    }

    private var canSave: Bool {
        guard draft.sets.allSatisfy({ $0.rpe.map { (1...10).contains($0) } ?? true }) else { return false }
        let completedSets = draft.sets.filter { $0.isComplete && !$0.isWarmup }
        return !completedSets.isEmpty && completedSets.allSatisfy { set in
            guard let exercise = draft.exercises.first(where: { $0.id == set.prescriptionID }) else { return false }
            let trackingKind = ExerciseTrackingKind(exercise.trackingType ?? "Weight + Reps")
            guard let reps = set.reps, reps > 0 else { return false }
            return !trackingKind.requiresWeight || set.weight != nil
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Workout")
                .font(LiftTypography.cardTitle)

            DatePicker("Started", selection: $draft.startedAt, displayedComponents: [.date, .hourAndMinute])
                .font(.subheadline.weight(.semibold))
            DatePicker("Completed", selection: $draft.completedAt, displayedComponents: [.date, .hourAndMinute])
                .font(.subheadline.weight(.semibold))
            Text("Duration: \(MeasurementFormatting.shortDurationText(max(0, draft.completedAt.timeIntervalSince(draft.startedAt))))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftMuted)

            Stepper(draft.effort == 0 ? "Effort: Not recorded" : "Effort \(draft.effort)/5", value: $draft.effort, in: 0...5)
                .font(.subheadline.weight(.semibold))

            TextField("Notes", text: $notes, axis: .vertical)
                .lineLimit(3...6)
                .padding(10)
                .background(Color.liftCardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("workoutEdit.notes")
        }
        .padding(14)
        .liftSurface()
    }

    private func exerciseSection(_ exercise: WorkoutExerciseSnapshot, exerciseSets: [WorkoutSetLog]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(exercise.exerciseName)
                        .font(LiftTypography.cardTitle)
                    if let machineLoadType = exercise.machineLoadType {
                        Text(machineLoadType.rawValue).font(.caption).foregroundStyle(Color.liftMuted)
                    }
                    Text(exercise.bodyPart)
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Spacer()
                Button {
                    addSet(to: exercise)
                } label: {
                    Label("Set", systemImage: "plus")
                        .font(LiftTypography.compactEmphasis)
                }
                .buttonStyle(.bordered)
            }

            if exerciseSets.isEmpty {
                Text("No sets logged.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            } else {
                ForEach(exerciseSets) { set in
                    setRow(set, exercise: exercise)
                }
            }
            if !canSave {
                Text("Before saving, enter valid reps or duration and required weight. RPE must be 1–10 or None.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
        }
        .padding(14)
        .liftSurface()
    }

    private func setRow(_ set: WorkoutSetLog, exercise: WorkoutExerciseSnapshot) -> some View {
        let binding = setBinding(for: set)
        return VStack(spacing: 8) {
            HStack {
                Toggle(set.isWarmup ? "Warm-up \(set.setNumber)" : "Set \(set.setNumber)", isOn: binding.isComplete)
                    .font(LiftTypography.rowEmphasis)
                Button(role: .destructive) {
                    deleteSet(set, from: exercise)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete set \(set.setNumber)")
            }

            HStack(spacing: 8) {
                let trackingKind = ExerciseTrackingKind(exercise.trackingType ?? "Weight + Reps")
                editableField(trackingKind.usesDuration ? "Sec" : "Reps", value: intBinding(binding.reps))
                if trackingKind.requiresWeight {
                    editableField(
                        trackingKind == .assistedBodyweight ? "Assist" : draft.unit.shortLabel.uppercased(),
                        value: doubleBinding(binding.weight)
                    )
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("RPE (1–10)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.liftMuted)
                    Picker("Set \(set.setNumber) RPE", selection: binding.rpe) {
                        Text("None").tag(nil as Int?)
                        ForEach(1...10, id: \.self) { value in
                            Text("\(value)").tag(Optional(value))
                        }
                        if let rpe = set.rpe, !(1...10).contains(rpe) {
                            Text("Invalid: \(rpe)").tag(Optional(rpe))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget)
                    .background(Color.liftCard)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            if let rpe = set.rpe, !(1...10).contains(rpe) {
                Text("Choose an RPE from 1 to 10, or None, before saving.")
                    .font(.caption)
                    .foregroundStyle(Color.liftRed)
            }
        }
        .padding(10)
        .background(Color.liftCardRaised.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func editableField(_ title: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.liftMuted)
            TextField("-", text: value)
                .accessibilityLabel(title)
                .keyboardType(.decimalPad)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .padding(.horizontal, 10)
                .frame(height: 40)
                .background(Color.liftCard)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private func sets(for exercise: WorkoutExerciseSnapshot) -> [WorkoutSetLog] {
        draft.sets
            .filter { $0.prescriptionID == exercise.id }
            .sorted { $0.setNumber < $1.setNumber }
    }

    private func addSet(to exercise: WorkoutExerciseSnapshot) {
        let nextSetNumber = (sets(for: exercise).map(\.setNumber).max() ?? 0) + 1
        draft.sets.append(WorkoutSetLog(
            id: UUID(),
            prescriptionID: exercise.id,
            performedAt: draft.completedAt,
            setNumber: nextSetNumber,
            weight: nil,
            reps: nil,
            rpe: nil,
            isWarmup: false,
            isComplete: true,
            workoutID: draft.id,
            recordedUnit: draft.unit,
            completionSource: .manual
        ))
    }

    private func deleteSet(_ set: WorkoutSetLog, from exercise: WorkoutExerciseSnapshot) {
        draft.sets.removeAll { $0.id == set.id }
        renumberSets(for: exercise.id)
    }

    private func renumberSets(for exerciseID: UUID) {
        let IDs = draft.sets
            .filter { $0.prescriptionID == exerciseID }
            .sorted { $0.setNumber < $1.setNumber }
            .map(\.id)
        for (offset, id) in IDs.enumerated() {
            guard let index = draft.sets.firstIndex(where: { $0.id == id }) else { continue }
            draft.sets[index].setNumber = offset + 1
        }
    }

    private func setBinding(for set: WorkoutSetLog) -> Binding<WorkoutSetLog> {
        Binding(
            // SwiftUI can read a removed row while its controls are being dismantled.
            get: { draft.sets.first(where: { $0.id == set.id }) ?? set },
            set: { updated in
                guard let index = draft.sets.firstIndex(where: { $0.id == set.id }) else { return }
                draft.sets[index] = updated
            }
        )
    }

    private func intBinding(_ value: Binding<Int?>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue.map { "\($0)" } ?? "" },
            set: { value.wrappedValue = Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        )
    }

    private func doubleBinding(_ value: Binding<Double?>) -> Binding<String> {
        Binding(
            get: {
                guard let number = value.wrappedValue else { return "" }
                return number.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(number))" : "\(number)"
            },
            set: { value.wrappedValue = Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        )
    }

    private func normalizedSets(for workout: CompletedWorkout) -> [WorkoutSetLog] {
        workout.sets.map { set in
            var normalized = set
            normalized.workoutID = workout.id
            normalized.performedAt = min(max(set.performedAt, workout.startedAt), workout.completedAt)
            if let weight = set.weight {
                normalized.weight = MeasurementFormatting.convert(weight, from: set.recordedUnit, to: workout.unit)
            }
            normalized.recordedUnit = workout.unit
            normalized.completionSource = normalized.completionSource ?? .manual
            return normalized
        }
    }

    private func normalizedExercises(for workout: CompletedWorkout) -> [WorkoutExerciseSnapshot] {
        let workingSetCounts = Dictionary(
            grouping: workout.sets.filter { !$0.isWarmup },
            by: \.prescriptionID
        ).mapValues { $0.count }
        return workout.exercises.map { exercise in
            var normalized = exercise
            normalized.targetSets = max(
                normalized.targetSets,
                workingSetCounts[exercise.id] ?? 0
            )
            return normalized
        }
    }
}

struct WorkoutRepeatChoiceView: View {
    enum Choice { case plan, saved }
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let workout: CompletedWorkout
    let session: WorkoutSession?
    let savedChoiceTitle: String
    let onChoose: (Choice) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let session {
                        let prescriptions = appState.prescriptions(for: session)
                        Text("Current plan · \(session.name)").font(.headline)
                        Text("Start with the plan's exercises and targets. Weight and rep entries start empty.")
                            .font(.subheadline).foregroundStyle(Color.liftMuted)
                        ForEach(prescriptions) { prescription in
                            LabeledContent(prescription.exerciseName, value: "\(prescription.sets) × \(prescription.reps)")
                        }
                        Button("Use my plan") { onChoose(.plan) }
                            .accessibilityIdentifier("workout.repeat.plan")
                            .disabled(prescriptions.isEmpty || appState.activeWorkout != nil)
                    } else {
                        Text("Original plan unavailable")
                        Text("This workout has no available plan. You can still repeat its logged exercises and sets.")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                    }
                }
                Section {
                    Text("\(workout.name) · \(workout.completedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.headline)
                    Text("Copy the exercises, substitutions, machine setups, and sets actually logged. Weights and reps are prefilled; sets start unchecked. Your plan stays unchanged.")
                        .font(.subheadline).foregroundStyle(Color.liftMuted)
                    ForEach(workout.exercises.sorted { $0.order < $1.order }) { exercise in
                        let sets = workout.sets.filter { $0.prescriptionID == exercise.id && $0.isComplete }
                        if !sets.isEmpty {
                            LabeledContent(exercise.exerciseName, value: "\(sets.filter { !$0.isWarmup }.count) working · \(sets.filter(\.isWarmup).count) warm-up")
                        }
                    }
                    Button(savedChoiceTitle) { onChoose(.saved) }
                        .accessibilityIdentifier("workout.repeat.saved")
                        .disabled(!workout.sets.contains(where: \.isComplete) || appState.activeWorkout != nil)
                }
            }
            .navigationTitle("How do you want to start?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct WorkoutSharingEditor: View {
    @EnvironmentObject private var appState: AppState
    let workoutID: UUID
    let name: String
    let ownerID: UUID
    let generation: UUID
    @State private var baseline: WorkoutShareBaseline?
    @State private var selection: WorkoutShareAudience?
    @State private var title = ""
    @State private var detail = ""
    @State private var message = ""
    @State private var busy = false
    @State private var needsReload = true
    @State private var readID: UUID?
    @State private var saving = false

    private var expanded: Binding<Bool> {
        Binding(get: { readID != nil }, set: { open in
            guard !saving, open != (readID != nil) else { return }
            readID = open ? UUID() : nil
            baseline = nil
            selection = nil
            message = ""
            needsReload = true
            busy = open
        })
    }

    private var current: Bool {
        appState.canPresentRemoteData && !appState.isDemoMode && appState.currentProfile.id == ownerID
            && appState.remotePresentationGeneration == generation
            && appState.completedWorkouts.contains { $0.id == workoutID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup("Workout sharing", isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if let baseline {
                        Text("Last confirmed audience · \(baseline.audience.label)").font(.subheadline.bold())
                        Text("Shares exercises, completed sets, loads, duration and effort as they sync. Private sets, notes and plan details stay hidden.")
                        Picker("Share with", selection: $selection) {
                            Text("Choose audience").tag(WorkoutShareAudience?.none)
                            ForEach(WorkoutShareAudience.allCases) { audience in
                                Text(audience.label).tag(Optional(audience))
                            }
                        }.pickerStyle(.menu)
                        if selection == .private {
                            Text("Stop sharing this workout and keep it in your history.")
                        } else {
                            if selection == .public {
                                Text("Anyone who can view your public profile may see this workout, including signed-out visitors.")
                            } else {
                                Text("Your profile visibility also applies.")
                            }
                            TextField("Shared title", text: $title)
                            TextField("Description (optional)", text: $detail, axis: .vertical).lineLimit(2...5)
                            if title.count > 120 || detail.count > 1000 {
                                Text("Use up to 120 characters for the title and 1,000 for the description.")
                            }
                        }
                        Button("Confirm sharing choice") { Task { await save() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(needsReload || selection == nil || (selection == .private
                                ? baseline.audience == .private
                                : title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 120 || detail.count > 1000))
                    }
                    if busy { ProgressView() }
                    if !message.isEmpty { Text(message) }
                    if needsReload && !busy {
                        Button("Reload saved audience") { readID = UUID() }
                    }
                }.textFieldStyle(.roundedBorder).font(.subheadline).disabled(busy).padding(.top, 8)
            }
        }
        .padding(14).liftSurface()
        .task(id: readID) { [readID] in
            if let readID { await load(readID) }
        }
    }

    private func load(_ request: UUID) async {
        guard current, request == readID, !saving else { return }
        busy = true
        defer { if request == readID { busy = false } }
        do {
            let rows = try await appState.serviceContainer.workoutSync.ownWorkoutShares(workoutIDs: [workoutID], ownerID: ownerID)
            guard current, request == readID, !Task.isCancelled else { return }
            guard let saved = rows[workoutID] else { throw WorkoutSharingError.invalidResponse }
            if baseline == nil {
                selection = saved.audience == .private ? nil : saved.audience
                title = saved.record?.title ?? (name.isEmpty ? "Completed workout" : name)
                detail = saved.record?.detail ?? ""
                message = ""
            } else {
                message = "Your draft is retained. Review the saved audience before confirming."
            }
            baseline = saved
            needsReload = false
        } catch {
            guard current, request == readID, !Task.isCancelled else { return }
            needsReload = true
            message = "Sharing unavailable. Check workout sync and reload."
        }
    }

    private func save() async {
        guard current, !busy, !needsReload, let baseline, let selection else { return }
        saving = true
        busy = true
        defer { saving = false; busy = false }
        do {
            let result = try await appState.serviceContainer.workoutSync.setWorkoutSharing(
                audience: selection, title: title, detail: detail, baseline: baseline, ownerID: ownerID
            )
            guard current else { return }
            self.baseline = result
            message = "Saved · \(result.audience.label)"
        } catch {
            needsReload = true
            message = (error as? WorkoutSharingError)?.localizedDescription ?? "Sharing could not be confirmed. Reload to check the saved choice."
        }
    }
}
