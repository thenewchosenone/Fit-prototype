import Foundation

extension DemoRepository {
    func startWorkout(
        session: WorkoutSession,
        planID: UUID?,
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem,
        historyDate: Date? = nil,
        at startedAt: Date = .now
    ) -> ActiveWorkoutState? {
        guard activeWorkout == nil else { return nil }
        let snapshots = resolvedWorkoutPrescriptions(sessionID: session.id, at: historyDate ?? startedAt)
            .map(exerciseSnapshot)
        var workout = ActiveWorkoutState(
            id: UUID(),
            source: .planned,
            sourceSessionID: session.id,
            sourcePlanID: planID,
            sourceWeekID: session.weekID,
            name: session.name,
            dayLabel: session.day,
            startedAt: startedAt,
            historyDate: historyDate.map { Calendar.current.startOfDay(for: $0) },
            pausedAt: nil,
            accumulatedPausedTime: 0,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            exercises: snapshots,
            automaticRestTimerEnabled: workoutPreferences.defaultRestTimerEnabled,
            restTimerEndsAt: nil,
            restTimerExerciseID: nil
        )
        workout.exercises = snapshots.map { applyingRecentMachineSetup(to: $0, in: workout) }
        activeWorkout = workout
        createInitialSetLogs(for: workout)
        scheduleWorkoutSnapshotPersistence()
        return workout
    }

    @discardableResult
    func startFreestyleWorkout(
        name: String = "Freestyle Workout",
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem,
        historyDate: Date? = nil,
        at startedAt: Date = .now
    ) -> ActiveWorkoutState? {
        guard activeWorkout == nil else { return nil }
        let workout = ActiveWorkoutState(
            id: UUID(),
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            sourceWeekID: nil,
            name: name,
            dayLabel: (historyDate ?? startedAt).formatted(.dateTime.weekday(.wide)),
            startedAt: startedAt,
            historyDate: historyDate.map { Calendar.current.startOfDay(for: $0) },
            pausedAt: nil,
            accumulatedPausedTime: 0,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            exercises: [],
            automaticRestTimerEnabled: workoutPreferences.defaultRestTimerEnabled,
            restTimerEndsAt: nil,
            restTimerExerciseID: nil
        )
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
        return workout
    }

    @discardableResult
    func repeatWorkout(
        _ completedWorkout: CompletedWorkout,
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem,
        at startedAt: Date = .now
    ) -> ActiveWorkoutState? {
        guard activeWorkout == nil else { return nil }
        let newWorkoutID = UUID()
        let previousLogs = Dictionary(grouping: completedWorkout.sets.filter(\.isComplete), by: \.prescriptionID)
        let originals = completedWorkout.exercises.sorted { $0.order < $1.order }
            .filter { !(previousLogs[$0.id] ?? []).isEmpty }
        guard !originals.isEmpty else { return nil }
        let exercises = originals.enumerated().map { index, original in
            var copy = original
            copy.id = UUID()
            copy.order = index
            return copy
        }
        let workout = ActiveWorkoutState(
            id: newWorkoutID,
            source: completedWorkout.source,
            sourceSessionID: completedWorkout.sourceSessionID,
            sourcePlanID: completedWorkout.sourcePlanID,
            sourceWeekID: nil,
            name: completedWorkout.name,
            dayLabel: startedAt.formatted(.dateTime.weekday(.wide)),
            startedAt: startedAt,
            historyDate: nil,
            pausedAt: nil,
            accumulatedPausedTime: 0,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            exercises: exercises,
            automaticRestTimerEnabled: workoutPreferences.defaultRestTimerEnabled,
            restTimerEndsAt: nil,
            restTimerExerciseID: nil
        )
        activeWorkout = workout
        for (original, exercise) in zip(originals, exercises) {
            let priorSets = (previousLogs[original.id] ?? []).sorted { $0.setNumber < $1.setNumber }
            for (index, prior) in priorSets.enumerated() {
                workoutSetLogs.append(
                    WorkoutSetLog(
                        id: UUID(),
                        prescriptionID: exercise.id,
                        performedAt: startedAt,
                        setNumber: index + 1,
                        weight: prior.weight.map { MeasurementFormatting.convert($0, from: prior.recordedUnit, to: unit) },
                        reps: prior.reps,
                        rpe: nil,
                        isWarmup: prior.isWarmup,
                        isComplete: false,
                        workoutID: newWorkoutID,
                        recordedUnit: unit
                    )
                )
            }
        }
        scheduleWorkoutSnapshotPersistence()
        return workout
    }

    func addExercisesToActiveWorkout(_ exercises: [TrainingExerciseCatalogItem]) {
        guard var workout = activeWorkout else { return }
        var existingExerciseIDs = Set(workout.exercises.map(\.exerciseID))
        let newExercises = exercises.filter { existingExerciseIDs.insert($0.id).inserted }
        guard !newExercises.isEmpty else { return }
        let nextOrder = workout.exercises.count
        for (offset, exercise) in newExercises.enumerated() {
            let snapshot = WorkoutExerciseSnapshot(
                id: UUID(),
                sourcePrescriptionID: nil,
                exerciseID: exercise.id,
                exerciseName: exercise.name,
                bodyPart: exercise.bodyPart,
                equipment: exercise.equipment,
                targetSets: exercise.defaultSets,
                targetReps: exercise.defaultReps,
                restSeconds: exercise.defaultRestSeconds,
                order: nextOrder + offset,
                notes: "",
                rankingExerciseID: exercise.rankingExerciseID,
                muscleProfile: exercise.resolvedMuscleProfile,
                demonstrationMediaID: exercise.demonstrationMediaID,
                trackingType: exercise.trackingType
            )
            workout.exercises.append(applyingRecentMachineSetup(to: snapshot, in: workout))
            for setNumber in 1...max(1, snapshot.targetSets) {
                workoutSetLogs.append(
                    WorkoutSetLog(
                        id: UUID(),
                        prescriptionID: snapshot.id,
                        performedAt: .now,
                        setNumber: setNumber,
                        weight: nil,
                        reps: nil,
                        rpe: nil,
                        isWarmup: false,
                        isComplete: false,
                        workoutID: workout.id,
                        recordedUnit: workout.unit
                    )
                )
            }
        }
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func removeExerciseFromActiveWorkout(_ exercise: WorkoutExerciseSnapshot) {
        guard var workout = activeWorkout else { return }
        workout.exercises.removeAll { $0.id == exercise.id }
        normalizeActiveExerciseOrder(&workout)
        workoutSetLogs.removeAll { $0.workoutID == workout.id && $0.prescriptionID == exercise.id }
        if workout.restTimerExerciseID == exercise.id {
            workout.restTimerEndsAt = nil
            workout.restTimerExerciseID = nil
        }
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func setRestTimeForActiveWorkoutExercise(_ exerciseID: UUID, seconds: Int) {
        guard var workout = activeWorkout,
              let index = workout.exercises.firstIndex(where: { $0.id == exerciseID }) else { return }
        workout.exercises[index].restSeconds = seconds
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func setMachineLoadTypeForActiveWorkoutExercise(_ exerciseID: UUID, type: MachineLoadType?) {
        guard var workout = activeWorkout,
              let index = workout.exercises.firstIndex(where: { $0.id == exerciseID }) else { return }
        workout.exercises[index].machineLoadType = type
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    @discardableResult
    func reorderActiveWorkout(exerciseIDs: [UUID]) -> Bool {
        guard var workout = activeWorkout else { return false }
        let currentIDs = Set(workout.exercises.map(\.id))
        guard currentIDs == Set(exerciseIDs), exerciseIDs.count == workout.exercises.count else { return false }
        let lookup = Dictionary(uniqueKeysWithValues: workout.exercises.map { ($0.id, $0) })
        workout.exercises = exerciseIDs.enumerated().compactMap { index, id in
            guard var exercise = lookup[id] else { return nil }
            exercise.order = index
            return exercise
        }
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
        return true
    }

    @discardableResult
    func moveActiveWorkoutExercise(_ exerciseID: UUID, direction: Int) -> Bool {
        guard var workout = activeWorkout,
              let index = workout.exercises.firstIndex(where: { $0.id == exerciseID }) else { return false }
        let target = max(0, min(workout.exercises.count - 1, index + direction))
        guard target != index else { return false }
        let moved = workout.exercises.remove(at: index)
        workout.exercises.insert(moved, at: target)
        normalizeActiveExerciseOrder(&workout)
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
        return true
    }

    func setAutomaticRestTimerEnabledForActiveWorkout(_ enabled: Bool) {
        guard var workout = activeWorkout else { return }
        workout.automaticRestTimerEnabled = enabled
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    @discardableResult
    func substituteActiveWorkoutExercise(
        currentExerciseID: UUID,
        substitute: TrainingExerciseCatalogItem
    ) -> WorkoutExerciseSnapshot? {
        guard var workout = activeWorkout,
              let index = workout.exercises.firstIndex(where: { $0.id == currentExerciseID }) else { return nil }
        let current = workout.exercises[index]
        let completedSets = workoutSetLogs.filter {
            $0.workoutID == workout.id && $0.prescriptionID == current.id && $0.isComplete && !$0.isWarmup
        }
        let remainingSets = current.targetSets - completedSets.count
        guard remainingSets > 0 else { return nil }
        for logIndex in workoutSetLogs.indices where
            workoutSetLogs[logIndex].workoutID == workout.id &&
            workoutSetLogs[logIndex].prescriptionID == current.id &&
            !workoutSetLogs[logIndex].isComplete {
            workoutSetLogs[logIndex].weight = nil
            workoutSetLogs[logIndex].reps = nil
            workoutSetLogs[logIndex].rpe = nil
        }

        if completedSets.isEmpty {
            let replacement = replacementSnapshot(from: current, substitute: substitute, preserveID: true)
            workout.exercises[index] = applyingRecentMachineSetup(to: replacement, in: workout)
            activeWorkout = workout
            scheduleWorkoutSnapshotPersistence()
            return workout.exercises[index]
        }

        workout.exercises[index].targetSets = completedSets.count
        var replacement = applyingRecentMachineSetup(
            to: replacementSnapshot(from: current, substitute: substitute, preserveID: false), in: workout
        )
        replacement.sourcePrescriptionID = current.sourcePrescriptionID
        replacement.targetSets = remainingSets
        workout.exercises.insert(replacement, at: index + 1)
        normalizeActiveExerciseOrder(&workout)
        workoutSetLogs.removeAll {
            $0.workoutID == workout.id && $0.prescriptionID == current.id && !$0.isComplete && !$0.isWarmup
        }
        for setNumber in 1...remainingSets {
            workoutSetLogs.append(
                WorkoutSetLog(
                    id: UUID(),
                    prescriptionID: replacement.id,
                    performedAt: .now,
                    setNumber: setNumber,
                    weight: nil,
                    reps: nil,
                    rpe: nil,
                    isWarmup: false,
                    isComplete: false,
                    workoutID: workout.id,
                    recordedUnit: workout.unit
                )
            )
        }
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
        return replacement
    }

    @discardableResult
    func updateSourcePlanFromActiveWorkout() -> Bool {
        guard var workout = activeWorkout,
              let sessionID = workout.sourceSessionID,
              let session = workoutSessions.first(where: { $0.id == sessionID }),
              let week = workoutWeeks.first(where: { $0.id == session.weekID }),
              workoutPlans.contains(where: { $0.id == week.planID }),
              workout.sourcePlanID == nil || workout.sourcePlanID == week.planID else { return false }
        let existingIDs = Set(workoutPrescriptions.filter { $0.sessionID == sessionID }.map(\.id))
        var usedPrescriptionIDs = Set<UUID>()
        let updatedPrescriptions = workout.exercises.indices.sorted {
            workout.exercises[$0].order < workout.exercises[$1].order
        }.map { index in
            let exercise = workout.exercises[index]
            let prescriptionID: UUID
            if let sourceID = exercise.sourcePrescriptionID, existingIDs.contains(sourceID),
               usedPrescriptionIDs.insert(sourceID).inserted {
                prescriptionID = sourceID
            } else {
                prescriptionID = UUID()
            }
            workout.exercises[index].sourcePrescriptionID = prescriptionID
            return WorkoutExercisePrescription(
                id: prescriptionID,
                sessionID: sessionID,
                exerciseID: exercise.exerciseID,
                exerciseName: exercise.exerciseName,
                bodyPart: exercise.bodyPart,
                equipment: exercise.equipment,
                sets: exercise.targetSets,
                reps: exercise.targetReps,
                restSeconds: exercise.restSeconds,
                order: exercise.order,
                notes: exercise.notes,
                substitutionExerciseIDs: exercise.substitutionExerciseIDs,
                muscleProfile: exercise.muscleProfile,
                targetRIR: exercise.targetRIR,
                trainingMaxPercentage: exercise.trainingMaxPercentage,
                targetLoadKilograms: exercise.targetLoadKilograms,
                supersetGroup: exercise.supersetGroup,
                supersetRestSeconds: exercise.supersetRestSeconds
            )
        }
        let removedIDs = existingIDs.subtracting(updatedPrescriptions.map(\.id))
        workoutPrescriptions.removeAll { $0.sessionID == sessionID }
        workoutSetLogs.removeAll { $0.workoutID == nil && removedIDs.contains($0.prescriptionID) }
        workoutPrescriptions += updatedPrescriptions.sorted { $0.order < $1.order }
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
        return true
    }

    func pauseActiveWorkout(at date: Date = .now) {
        guard var workout = activeWorkout, workout.pausedAt == nil else { return }
        workout.pausedAt = date
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func resumeActiveWorkout(at date: Date = .now) {
        guard var workout = activeWorkout, let pausedAt = workout.pausedAt else { return }
        workout.accumulatedPausedTime += max(0, date.timeIntervalSince(pausedAt))
        workout.pausedAt = nil
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func updateActiveRestTimer(endsAt: Date?, exerciseID: UUID?) {
        guard var workout = activeWorkout else { return }
        workout.restTimerEndsAt = endsAt
        workout.restTimerExerciseID = exerciseID
        activeWorkout = workout
        scheduleWorkoutSnapshotPersistence()
    }

    func discardActiveWorkout() {
        guard let workoutID = activeWorkout?.id else { return }
        workoutSetLogs.removeAll { $0.workoutID == workoutID }
        activeWorkout = nil
        scheduleWorkoutSnapshotPersistence()
    }

    func clearActiveWorkoutDraft() {
        discardActiveWorkout()
    }

    @discardableResult
    func finishActiveWorkout(effort: Int, notes: String, at completedAt: Date = .now) -> CompletedWorkout? {
        guard let workout = activeWorkout else { return nil }
        let logs = workoutSetLogs.filter { $0.workoutID == workout.id }
        guard logs.contains(where: { $0.isComplete && !$0.isWarmup }) else { return nil }
        let elapsedDuration = workout.elapsedDuration(at: completedAt)
        let historyCompletedAt = workout.historyCompletionDate(at: completedAt)
        let safeCompletedAt = historyCompletedAt ?? max(completedAt, workout.startedAt)
        let effectiveStartedAt = historyCompletedAt.map { $0.addingTimeInterval(-elapsedDuration) } ?? workout.startedAt
        let effectiveLogs = logs.map { log -> WorkoutSetLog in
            guard historyCompletedAt != nil else { return log }
            var adjusted = log
            adjusted.performedAt = effectiveStartedAt.addingTimeInterval(
                min(max(log.performedAt.timeIntervalSince(workout.startedAt), 0), elapsedDuration)
            )
            return adjusted
        }
        let completed = CompletedWorkout(
            id: workout.id,
            source: workout.source,
            sourceSessionID: workout.sourceSessionID,
            sourcePlanID: workout.sourcePlanID,
            name: workout.name,
            dayLabel: workout.dayLabel,
            startedAt: effectiveStartedAt,
            completedAt: safeCompletedAt,
            duration: elapsedDuration,
            effort: min(max(effort, 0), 5),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            gymID: workout.gymID,
            bodyweight: workout.bodyweight,
            unit: workout.unit,
            exercises: workout.exercises,
            sets: effectiveLogs,
            linkedSubmissionIDs: []
        )
        deletedCompletedWorkoutIDs.remove(completed.id)
        completedWorkouts.insert(completed, at: 0)
        workoutSetLogs.removeAll { $0.workoutID == workout.id }
        activeWorkout = nil
        rebuildWorkoutHistoryDerivedState()
        scheduleWorkoutSnapshotPersistence()
        return completed
    }

    func deleteCompletedWorkout(_ workout: CompletedWorkout) {
        deletedCompletedWorkoutIDs.insert(workout.id)
        completedWorkouts.removeAll { $0.id == workout.id }
        pendingCompletedWorkoutUploads.removeAll { $0.id == workout.id }
        pendingWorkoutPRSubmissions.removeAll {
            $0.candidate.completedWorkoutID == workout.id && $0.state != .submitted
        }
        scheduleWorkoutSnapshotPersistence()
    }

    func updateCompletedWorkout(_ workout: CompletedWorkout) {
        guard let index = completedWorkouts.firstIndex(where: { $0.id == workout.id }) else { return }
        deletedCompletedWorkoutIDs.remove(workout.id)
        completedWorkouts[index] = workout
        completedWorkouts.sort { $0.completedAt > $1.completedAt }
        rebuildWorkoutHistoryDerivedState()
        scheduleWorkoutSnapshotPersistence()
    }

    func linkSubmission(_ submissionID: UUID, to workoutID: UUID) {
        guard let index = completedWorkouts.firstIndex(where: { $0.id == workoutID }) else { return }
        if !completedWorkouts[index].linkedSubmissionIDs.contains(submissionID) {
            completedWorkouts[index].linkedSubmissionIDs.append(submissionID)
        }
        rebuildWorkoutHistoryDerivedState()
        scheduleWorkoutSnapshotPersistence()
    }

    func upsertPendingPRSubmission(_ pending: PendingWorkoutPRSubmission) {
        if let index = pendingWorkoutPRSubmissions.firstIndex(where: { $0.candidate.setID == pending.candidate.setID }) {
            pendingWorkoutPRSubmissions[index] = pending
        } else {
            pendingWorkoutPRSubmissions.append(pending)
        }
        scheduleWorkoutSnapshotPersistence()
    }

    func removePendingPRSubmissions(ids: Set<UUID>) {
        pendingWorkoutPRSubmissions.removeAll { ids.contains($0.id) }
        scheduleWorkoutSnapshotPersistence()
    }

    func clearPendingPRSubmissions() {
        pendingWorkoutPRSubmissions.removeAll()
        scheduleWorkoutSnapshotPersistence()
    }

    private func applyingRecentMachineSetup(to snapshot: WorkoutExerciseSnapshot, in workout: ActiveWorkoutState) -> WorkoutExerciseSnapshot {
        guard MachineLoadType.applies(to: snapshot.equipment, trackingType: snapshot.trackingType ?? "Weight + Reps"),
              let last = CompletedWorkout.lastRecordedMachineSetup(
                for: snapshot.exerciseID,
                planID: workout.sourcePlanID,
                before: workout.historyCompletionDate(at: workout.startedAt) ?? workout.startedAt,
                history: completedWorkouts
              ) else { return snapshot }
        var updated = snapshot
        updated.machineLoadType = last.type
        return updated
    }

    func exerciseSnapshot(_ prescription: WorkoutExercisePrescription) -> WorkoutExerciseSnapshot {
        let catalog = (MockData.trainingExerciseLibrary + customTrainingExercises).first { $0.id == prescription.exerciseID }
        return WorkoutExerciseSnapshot(
            id: UUID(),
            sourcePrescriptionID: prescription.id,
            exerciseID: prescription.exerciseID,
            exerciseName: prescription.exerciseName,
            bodyPart: prescription.bodyPart,
            equipment: prescription.equipment,
            targetSets: prescription.sets,
            targetReps: prescription.reps,
            restSeconds: prescription.restSeconds,
            order: prescription.order,
            notes: prescription.notes,
            substitutionExerciseIDs: prescription.substitutionExerciseIDs,
            rankingExerciseID: catalog?.rankingExerciseID,
            muscleProfile: prescription.muscleProfile ?? catalog?.resolvedMuscleProfile,
            targetRIR: prescription.targetRIR,
            trainingMaxPercentage: prescription.trainingMaxPercentage,
            targetLoadKilograms: prescription.targetLoadKilograms,
            demonstrationMediaID: catalog?.demonstrationMediaID,
            trackingType: catalog?.trackingType,
            supersetGroup: prescription.supersetGroup,
            supersetRestSeconds: prescription.supersetRestSeconds
        )
    }

    private func createInitialSetLogs(for workout: ActiveWorkoutState) {
        for exercise in workout.exercises {
            for setNumber in 1...max(1, exercise.targetSets) {
                workoutSetLogs.append(
                    WorkoutSetLog(
                        id: UUID(),
                        prescriptionID: exercise.id,
                        performedAt: workout.startedAt,
                        setNumber: setNumber,
                        weight: nil,
                        reps: nil,
                        rpe: nil,
                        isWarmup: false,
                        isComplete: false,
                        workoutID: workout.id,
                        recordedUnit: workout.unit
                    )
                )
            }
        }
    }

    func updateWorkoutSetLog(_ log: WorkoutSetLog) {
        if let index = workoutSetLogs.firstIndex(where: { $0.id == log.id }) {
            let previous = workoutSetLogs[index]
            guard previous != log else { return }
            var updated = log
            let valuesChanged = previous.weight != updated.weight || previous.reps != updated.reps
            if valuesChanged {
                updated.suppressAutoCompletion = false
            }
            workoutSetLogs[index] = updated
        } else {
            workoutSetLogs.append(log)
        }
    }

    @discardableResult
    func addWorkoutSetLog(
        prescriptionID: UUID,
        setNumber: Int? = nil,
        workoutID: UUID? = nil,
        unit: UnitSystem = .pounds,
        persistImmediately: Bool = true
    ) -> WorkoutSetLog {
        let nextNumber = setNumber ?? ((workoutSetLogs.filter { $0.prescriptionID == prescriptionID && $0.workoutID == workoutID }.map(\.setNumber).max() ?? 0) + 1)
        let log = WorkoutSetLog(id: UUID(), prescriptionID: prescriptionID, performedAt: .now, setNumber: nextNumber, weight: nil, reps: nil, rpe: nil, isWarmup: false, isComplete: false, workoutID: workoutID, recordedUnit: unit)
        workoutSetLogs.append(log)
        if persistImmediately {
            scheduleWorkoutSnapshotPersistence()
        }
        return log
    }

    func deleteWorkoutSetLog(_ log: WorkoutSetLog) {
        guard workoutSetLogs.contains(where: { $0.id == log.id }) else { return }
        var updatedLogs = workoutSetLogs
        updatedLogs.removeAll { $0.id == log.id }
        let remainingIndices = updatedLogs.indices
            .filter {
                updatedLogs[$0].prescriptionID == log.prescriptionID &&
                    updatedLogs[$0].workoutID == log.workoutID
            }
            .sorted { updatedLogs[$0].setNumber < updatedLogs[$1].setNumber }
        for (offset, index) in remainingIndices.enumerated() {
            updatedLogs[index].setNumber = offset + 1
        }
        workoutSetLogs = updatedLogs
    }

    @discardableResult
    func applyWorkoutSetCompletion(
        logID: UUID,
        isComplete: Bool,
        source: WorkoutSetCompletionSource
    ) -> WorkoutSetLog? {
        guard let index = workoutSetLogs.firstIndex(where: { $0.id == logID }) else { return nil }
        var log = workoutSetLogs[index]
        if !isComplete, log.completionSource == .automatic, source == .manual {
            log.suppressAutoCompletion = true
        }
        guard log.isComplete != isComplete ||
              log.completionSource != (isComplete ? source : nil) ||
              log.hasTriggeredRestTimer != isComplete ||
              log.suppressAutoCompletion != workoutSetLogs[index].suppressAutoCompletion else {
            return log
        }
        log.isComplete = isComplete
        log.performedAt = .now
        log.completionSource = isComplete ? source : nil
        log.hasTriggeredRestTimer = isComplete
        workoutSetLogs[index] = log
        return log
    }


    func workoutSummary(for session: WorkoutSession) -> WorkoutSummary {
        let prescriptions = workoutPrescriptions.filter { $0.sessionID == session.id }
        let prescriptionIDs = Set(prescriptions.map(\.id))
        let completedLogs = workoutSetLogs.filter { log in
            prescriptionIDs.contains(log.prescriptionID) &&
            log.isComplete &&
            !log.isWarmup &&
            Calendar.current.isDateInToday(log.performedAt)
        }
        let completedExerciseIDs = Set(completedLogs.map(\.prescriptionID))
        let weightRepsLogs = completedLogs.filter { trackingKind(for: $0, prescriptions: prescriptions) == .weightReps }
        let best = weightRepsLogs.max { lhs, rhs in
            (lhs.weight ?? 0) < (rhs.weight ?? 0)
        }
        let summaryUnit = activeWorkout?.unit ?? currentProfile.preferredUnit
        return WorkoutSummary(
            id: UUID(),
            sessionID: session.id,
            workoutName: session.name,
            completedExercises: completedExerciseIDs.count,
            totalExercises: prescriptions.count,
            totalSets: completedLogs.count,
            totalVolume: weightRepsLogs.reduce(0) { $0 + $1.volume(in: summaryUnit) },
            bestSet: best
        )
    }

    private func trackingKind(
        for log: WorkoutSetLog,
        prescriptions: [WorkoutExercisePrescription]
    ) -> ExerciseTrackingKind {
        guard let prescription = prescriptions.first(where: { $0.id == log.prescriptionID }) else { return .weightReps }
        let rawTrackingType = trainingExerciseCatalog.first(where: { $0.id == prescription.exerciseID })?.trackingType
        return ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps")
    }

    func saveWorkoutFeedback(sessionID: UUID, effort: Int, notes: String) {
        let feedback = WorkoutFeedback(
            id: UUID(),
            sessionID: sessionID,
            completedAt: .now,
            effort: min(max(effort, 1), 5),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        workoutFeedback.removeAll { $0.sessionID == sessionID && Calendar.current.isDateInToday($0.completedAt) }
        workoutFeedback.append(feedback)
        scheduleWorkoutSnapshotPersistence()
    }


    private func normalizeActiveExerciseOrder(_ workout: inout ActiveWorkoutState) {
        workout.exercises = workout.exercises.enumerated().map { index, exercise in
            var exercise = exercise
            exercise.order = index
            return exercise
        }
    }

    private func replacementSnapshot(
        from current: WorkoutExerciseSnapshot,
        substitute: TrainingExerciseCatalogItem,
        preserveID: Bool
    ) -> WorkoutExerciseSnapshot {
        return WorkoutExerciseSnapshot(
            id: preserveID ? current.id : UUID(),
            sourcePrescriptionID: preserveID ? current.sourcePrescriptionID : nil,
            exerciseID: substitute.id,
            exerciseName: substitute.name,
            bodyPart: substitute.bodyPart,
            equipment: substitute.equipment,
            targetSets: current.targetSets,
            targetReps: ExerciseTrackingKind(current.trackingType ?? "") == ExerciseTrackingKind(substitute.trackingType)
                ? current.targetReps : substitute.defaultReps,
            restSeconds: current.restSeconds,
            order: current.order,
            notes: current.notes,
            substitutionExerciseIDs: current.substitutionExerciseIDs,
            rankingExerciseID: substitute.rankingExerciseID,
            muscleProfile: substitute.resolvedMuscleProfile,
            targetRIR: current.targetRIR,
            trainingMaxPercentage: nil,
            targetLoadKilograms: nil,
            substitutedFromExerciseID: current.exerciseID,
            substitutedFromExerciseName: current.exerciseName,
            demonstrationMediaID: substitute.demonstrationMediaID,
            trackingType: substitute.trackingType,
            supersetGroup: current.supersetGroup,
            supersetRestSeconds: current.supersetRestSeconds
        )
    }

}
