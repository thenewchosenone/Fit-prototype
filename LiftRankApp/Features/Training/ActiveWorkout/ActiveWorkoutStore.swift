import Foundation


enum ActiveWorkoutFinishReadiness: Equatable {
    case unavailable
    case empty
    case incomplete(completedSets: Int, plannedSets: Int)
    case ready

}

struct ActiveWorkoutExerciseProgress: Equatable {
    let completedWorkingSets: Int
    let plannedWorkingSets: Int

    var isComplete: Bool {
        plannedWorkingSets > 0 && completedWorkingSets >= plannedWorkingSets
    }
}

struct ActiveWorkoutDisplayState: Equatable {
    let exercises: [WorkoutExerciseSnapshot]
    let completedWorkingSets: Int
    let plannedWorkingSets: Int
    let completedExercises: Int
    let totalVolume: Double
    let progressByExerciseID: [UUID: ActiveWorkoutExerciseProgress]
}

private struct ActiveWorkoutDisplayStateSignature: Equatable {
    struct ExerciseSignature: Equatable {
        let id: UUID
        let exerciseID: String
        let exerciseName: String
        let trackingType: String?
        let order: Int
        let targetSets: Int
        let machineLoadType: MachineLoadType?
    }

    let workoutID: UUID?
    let unit: UnitSystem?
    let exercises: [ExerciseSignature]
    let workoutSetLogsRevision: Int
}

private struct ActiveWorkoutSummarySignature: Equatable {
    struct ExerciseSignature: Equatable {
        let id: UUID
        let exerciseID: String
        let trackingType: String?
    }

    let workoutID: UUID
    let sourceSessionID: UUID?
    let workoutName: String
    let unit: UnitSystem
    let exercises: [ExerciseSignature]
    let workoutSetLogsRevision: Int
}

private struct PreviousWorkoutSetLookupSignature: Equatable {
    let activeWorkoutID: UUID?
    let historyCutoff: Date?
    let exerciseID: String
    let machineLoadType: MachineLoadType?
    let setNumbers: [Int]
    let completedWorkoutsRevision: Int
}

private struct ActiveWorkoutPRCandidatesSignature: Equatable {
    let workoutID: UUID
    let workoutSetLogsRevision: Int
    let completedWorkoutsRevision: Int
    let liftsRevision: Int
}

private struct ActiveWorkoutSetLogIndexSignature: Equatable {
    let workoutID: UUID
    let workoutSetLogsRevision: Int
}

private struct ActiveWorkoutSetLogIndex {
    let allLogs: [WorkoutSetLog]
    let logsByExerciseID: [UUID: [WorkoutSetLog]]
}

@MainActor
final class ActiveWorkoutStore {
    private let repository: any ActiveWorkoutRepository
    private let now: () -> Date
    private let restNotificationScheduler: any WorkoutRestNotificationScheduling
    private var cachedUserID: UUID
    private var cachedDisplayStateSignature: ActiveWorkoutDisplayStateSignature?
    private var cachedDisplayState: ActiveWorkoutDisplayState?
    private var cachedSummarySignature: ActiveWorkoutSummarySignature?
    private var cachedSummary: WorkoutSummary?
    private var cachedPreviousWorkoutSetLookupSignature: PreviousWorkoutSetLookupSignature?
    private var cachedPreviousWorkoutSetLookup: [Int: WorkoutSetLog]?
    private var cachedPRCandidatesSignature: ActiveWorkoutPRCandidatesSignature?
    private var cachedPRCandidates: (values: [WorkoutPRCandidate], at: Date, nextBenchmarkAt: Date?)?
    private var cachedSetLogIndexSignature: ActiveWorkoutSetLogIndexSignature?
    private var cachedSetLogIndex: ActiveWorkoutSetLogIndex?

    init(
        repository: any ActiveWorkoutRepository,
        now: @escaping () -> Date = { .now },
        restNotificationScheduler: any WorkoutRestNotificationScheduling = SystemWorkoutRestNotificationScheduler.shared
    ) {
        self.repository = repository
        self.now = now
        self.restNotificationScheduler = restNotificationScheduler
        self.cachedUserID = repository.currentProfile.id
    }

    var workout: ActiveWorkoutState? {
        resetAccountScopedDraftIfNeeded()
        return repository.activeWorkout
    }

    func synchronizeAccountScope() {
        resetAccountScopedDraftIfNeeded()
    }

    var displayState: ActiveWorkoutDisplayState {
        guard let workout else {
            return ActiveWorkoutDisplayState(
                exercises: [],
                completedWorkingSets: 0,
                plannedWorkingSets: 0,
                completedExercises: 0,
                totalVolume: 0,
                progressByExerciseID: [:]
            )
        }

        let exercises = workout.exercises.sorted { $0.order < $1.order }
        let signature = ActiveWorkoutDisplayStateSignature(
            workoutID: workout.id,
            unit: workout.unit,
            exercises: exercises.map {
                ActiveWorkoutDisplayStateSignature.ExerciseSignature(
                    id: $0.id,
                    exerciseID: $0.exerciseID,
                    exerciseName: $0.exerciseName,
                    trackingType: $0.trackingType,
                    order: $0.order,
                    targetSets: $0.targetSets,
                    machineLoadType: $0.machineLoadType
                )
            },
            workoutSetLogsRevision: repository.workoutSetLogsRevision
        )
        if let cachedDisplayState, cachedDisplayStateSignature == signature {
            return cachedDisplayState
        }

        let setLogIndex = activeSetLogIndex(for: workout.id)
        var progressByExerciseID: [UUID: ActiveWorkoutExerciseProgress] = [:]
        var completedWorkingSets = 0
        var plannedWorkingSets = 0
        var completedExerciseIDs: Set<UUID> = []
        var totalVolume = 0.0

        for exercise in exercises {
            let workingLogs = (setLogIndex.logsByExerciseID[exercise.id] ?? []).filter { !$0.isWarmup }
            let planned = workingLogs.isEmpty ? exercise.targetSets : workingLogs.count
            let completed = workingLogs.filter(\.isComplete).count
            completedWorkingSets += completed
            plannedWorkingSets += planned
            if planned > 0 && completed >= planned { completedExerciseIDs.insert(exercise.id) }
            totalVolume += workingLogs.filter(\.isComplete).reduce(0) { total, log in
                total + trackingAwareVolume(for: log, workout: workout)
            }
            progressByExerciseID[exercise.id] = ActiveWorkoutExerciseProgress(
                completedWorkingSets: completed,
                plannedWorkingSets: planned
            )
        }

        let displayState = ActiveWorkoutDisplayState(
            exercises: exercises,
            completedWorkingSets: completedWorkingSets,
            plannedWorkingSets: plannedWorkingSets,
            completedExercises: completedExerciseIDs.count,
            totalVolume: totalVolume,
            progressByExerciseID: progressByExerciseID
        )
        cachedDisplayState = displayState
        cachedDisplayStateSignature = signature
        return displayState
    }

    @discardableResult
    func startPlanned(
        session: WorkoutSession,
        planID: UUID?,
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem,
        historyDate: Date? = nil
    ) -> ActiveWorkoutState? {
        guard workout == nil else { return nil }
        let started = repository.startWorkout(
            session: session,
            planID: planID,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            historyDate: historyDate,
            at: now()
        )
        scheduleInactivityReminder(for: started)
        return started
    }

    @discardableResult
    func startFreestyle(
        name: String = "Freestyle Workout",
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem,
        historyDate: Date? = nil
    ) -> ActiveWorkoutState? {
        guard workout == nil else { return nil }
        let started = repository.startFreestyleWorkout(
            name: name,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            historyDate: historyDate,
            at: now()
        )
        scheduleInactivityReminder(for: started)
        return started
    }

    @discardableResult
    func repeatWorkout(
        _ completedWorkout: CompletedWorkout,
        gymID: UUID?,
        bodyweight: Double?,
        unit: UnitSystem
    ) -> ActiveWorkoutState? {
        guard workout == nil else { return nil }
        let started = repository.repeatWorkout(
            completedWorkout,
            gymID: gymID,
            bodyweight: bodyweight,
            unit: unit,
            at: now()
        )
        scheduleInactivityReminder(for: started)
        return started
    }

    func addExercises(_ exercises: [TrainingExerciseCatalogItem]) {
        repository.addExercisesToActiveWorkout(exercises)
    }

    @discardableResult
    func substituteExercise(
        _ exercise: WorkoutExerciseSnapshot,
        with substitute: TrainingExerciseCatalogItem
    ) -> WorkoutExerciseSnapshot? {
        repository.substituteActiveWorkoutExercise(
            currentExerciseID: exercise.id,
            substitute: substitute
        )
    }

    @discardableResult
    func updateSourcePlan() -> Bool {
        repository.updateSourcePlanFromActiveWorkout()
    }

    func setLogs(for exercise: WorkoutExerciseSnapshot) -> [WorkoutSetLog] {
        guard let workoutID = workout?.id else { return [] }
        return activeSetLogIndex(for: workoutID).logsByExerciseID[exercise.id] ?? []
    }

    func updateSet(_ log: WorkoutSetLog) {
        repository.updateWorkoutSetLog(log)
        if log.isComplete && !log.isWarmup, let workout {
            SystemWorkoutRestNotificationScheduler.shared.scheduleInactivityReminder(
                at: now().addingTimeInterval(2 * 60 * 60),
                workoutName: workout.name
            )
        }
    }

    func copyLastCompletedSetToEmptySets(in exercise: WorkoutExerciseSnapshot) {
        let logs = setLogs(for: exercise)
        guard let source = logs.last(where: { $0.isComplete && !$0.isWarmup }) else { return }
        for var log in logs where !log.isComplete && !log.isWarmup && log.setNumber > source.setNumber && log.reps == nil && log.weight == nil {
            log.reps = source.reps
            log.weight = source.weight
            log.recordedUnit = source.recordedUnit
            updateSet(log)
        }
    }

    @discardableResult
    func addSet(to exercise: WorkoutExerciseSnapshot, persistImmediately: Bool = true) -> WorkoutSetLog? {
        guard let workout else { return nil }
        let nextSetNumber = (setLogs(for: exercise).map(\.setNumber).max() ?? 0) + 1
        return repository.addWorkoutSetLog(
            prescriptionID: exercise.id,
            setNumber: nextSetNumber,
            workoutID: workout.id,
            unit: workout.unit,
            persistImmediately: persistImmediately
        )
    }

    func deleteSet(_ log: WorkoutSetLog) {
        repository.deleteWorkoutSetLog(log)
    }

    func prCandidates(existingLifts: [LiftSubmission], liftsRevision: Int, at date: Date? = nil) -> [WorkoutPRCandidate] {
        guard let workout else { return [] }
        let referenceDate = date ?? now()
        let completionDate = workout.historyCompletionDate(at: referenceDate) ?? max(referenceDate, workout.startedAt)
        let signature = ActiveWorkoutPRCandidatesSignature(
            workoutID: workout.id,
            workoutSetLogsRevision: repository.workoutSetLogsRevision,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            liftsRevision: liftsRevision
        )
        if let cachedPRCandidates, cachedPRCandidatesSignature == signature,
           completionDate >= cachedPRCandidates.at,
           cachedPRCandidates.nextBenchmarkAt.map({ completionDate <= $0 }) ?? true {
            return cachedPRCandidates.values
        }
        let sets = activeSetLogIndex(for: workout.id).allLogs
        let evaluation = WorkoutPRDetector.evaluateCandidates(
            workoutID: workout.id,
            exercises: workout.exercises,
            sets: sets,
            existingLifts: existingLifts,
            completedWorkouts: repository.completedWorkouts,
            excludingCompletedWorkoutID: nil,
            before: completionDate
        )
        cachedPRCandidates = (evaluation.candidates, completionDate, evaluation.nextBenchmarkAt)
        cachedPRCandidatesSignature = signature
        return evaluation.candidates
    }

    var completedWorkingSets: [WorkoutSetLog] {
        guard let workoutID = workout?.id else { return [] }
        return activeSetLogIndex(for: workoutID).allLogs.filter { $0.isComplete && !$0.isWarmup }
    }

    func exerciseProgress(for exercise: WorkoutExerciseSnapshot) -> ActiveWorkoutExerciseProgress {
        let workingLogs = setLogs(for: exercise).filter { !$0.isWarmup }
        let plannedSets = workingLogs.isEmpty ? exercise.targetSets : workingLogs.count
        let completedSets = workingLogs.filter(\.isComplete).count
        return ActiveWorkoutExerciseProgress(
            completedWorkingSets: completedSets,
            plannedWorkingSets: plannedSets
        )
    }

    func lastRecordedMachineSetup(for exerciseID: String) -> (type: MachineLoadType, date: Date)? {
        guard let workout else { return nil }
        return CompletedWorkout.lastRecordedMachineSetup(
            for: exerciseID,
            planID: workout.sourcePlanID,
            before: workout.historyCompletionDate(at: workout.startedAt) ?? workout.startedAt,
            history: repository.completedWorkouts
        )
    }

    func previousSetLogsBySetNumber(for exercise: WorkoutExerciseSnapshot, setNumbers: [Int]) -> [Int: WorkoutSetLog] {
        let neededSetNumbers = Array(Set(setNumbers)).sorted()
        guard !neededSetNumbers.isEmpty else { return [:] }

        let activeWorkout = workout
        let historyCutoff = activeWorkout.map { $0.historyCompletionDate(at: $0.startedAt) ?? $0.startedAt }
        let signature = PreviousWorkoutSetLookupSignature(
            activeWorkoutID: activeWorkout?.id,
            historyCutoff: historyCutoff,
            exerciseID: exercise.exerciseID,
            machineLoadType: exercise.machineLoadType,
            setNumbers: neededSetNumbers,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedPreviousWorkoutSetLookup,
           cachedPreviousWorkoutSetLookupSignature == signature {
            return cachedPreviousWorkoutSetLookup
        }

        let previousWorkout = repository.completedWorkouts
            .compactMap { workout -> (CompletedWorkout, WorkoutExerciseSnapshot, [WorkoutSetLog])? in
                if workout.id == activeWorkout?.id { return nil }
                if let historyCutoff, workout.completedAt >= historyCutoff { return nil }
                guard let previousExercise = workout.exercises.first(where: {
                    $0.exerciseID == exercise.exerciseID && $0.machineLoadType == exercise.machineLoadType
                }) else {
                    return nil
                }
                let workingLogs = workout.sets.filter {
                    $0.prescriptionID == previousExercise.id && $0.isComplete && !$0.isWarmup
                }
                guard !workingLogs.isEmpty else { return nil }
                return (workout, previousExercise, workingLogs)
            }
            .max { $0.0.completedAt < $1.0.completedAt }
        let needed = Set(neededSetNumbers)
        let result = Dictionary(uniqueKeysWithValues: (previousWorkout?.2 ?? []).compactMap { log in
            needed.contains(log.setNumber) ? (log.setNumber, log) : nil
        })
        cachedPreviousWorkoutSetLookup = result
        cachedPreviousWorkoutSetLookupSignature = signature
        return result
    }

    var finishReadiness: ActiveWorkoutFinishReadiness {
        guard workout != nil else { return .unavailable }
        let displayState = displayState
        let completedSets = displayState.completedWorkingSets
        guard completedSets > 0 else { return .empty }
        let plannedSets = displayState.plannedWorkingSets
        guard completedSets >= plannedSets else {
            return .incomplete(completedSets: completedSets, plannedSets: plannedSets)
        }
        return .ready
    }

    func pause() {
        repository.pauseActiveWorkout(at: now())
        SystemWorkoutRestNotificationScheduler.shared.cancelInactivityReminder()
    }

    func resume() {
        repository.resumeActiveWorkout(at: now())
        scheduleInactivityReminder(for: workout)
    }

    func updateRestTimer(endsAt: Date?, exerciseID: UUID?) {
        repository.updateActiveRestTimer(endsAt: endsAt, exerciseID: exerciseID)
        if endsAt == nil {
            restNotificationScheduler.cancel()
        }
    }

    func discard() {
        repository.discardActiveWorkout()
        restNotificationScheduler.cancel()
        SystemWorkoutRestNotificationScheduler.shared.cancelInactivityReminder()
        repository.scheduleWorkoutSnapshotPersistence()
    }

    func deleteCompletedWorkout(_ workout: CompletedWorkout) {
        repository.deleteCompletedWorkout(workout)
    }

    func updateCompletedWorkout(_ workout: CompletedWorkout) {
        repository.updateCompletedWorkout(workout)
    }

    func removeExercise(_ exercise: WorkoutExerciseSnapshot) {
        let shouldCancelRestTimer = workout?.restTimerExerciseID == exercise.id
        repository.removeExerciseFromActiveWorkout(exercise)
        if shouldCancelRestTimer {
            restNotificationScheduler.cancel()
        }
    }

    func setAutomaticRestTimerEnabled(_ enabled: Bool) {
        repository.setAutomaticRestTimerEnabledForActiveWorkout(enabled)
    }

    func setRestTime(for exerciseID: UUID, seconds: Int) {
        repository.setRestTimeForActiveWorkoutExercise(exerciseID, seconds: seconds)
    }

    func setMachineLoadType(for exerciseID: UUID, type: MachineLoadType?) {
        repository.setMachineLoadTypeForActiveWorkoutExercise(exerciseID, type: type)
    }

    func setAdaptiveRestTimerEnabled(_ enabled: Bool) {
        repository.workoutPreferences.adaptiveRestTimerEnabled = enabled
        repository.scheduleWorkoutSnapshotPersistence()
    }

    func setDefaultRestTimerEnabled(_ enabled: Bool) {
        repository.workoutPreferences.defaultRestTimerEnabled = enabled
        repository.scheduleWorkoutSnapshotPersistence()
    }

    @discardableResult
    func reorderExercises(_ exerciseIDs: [UUID]) -> Bool {
        repository.reorderActiveWorkout(exerciseIDs: exerciseIDs)
    }

    @discardableResult
    func moveExercise(_ exercise: WorkoutExerciseSnapshot, direction: Int) -> Bool {
        repository.moveActiveWorkoutExercise(exercise.id, direction: direction)
    }

    @discardableResult
    func finish(effort: Int, notes: String, at date: Date? = nil) -> CompletedWorkout? {
        guard finishReadiness != .unavailable, finishReadiness != .empty else { return nil }
        guard let completed = repository.finishActiveWorkout(effort: effort, notes: notes, at: date ?? now()) else {
            return nil
        }
        repository.scheduleWorkoutSnapshotPersistence()
        return completed
    }

    func finishCommitted() {
        restNotificationScheduler.cancel()
    }

    func summary() -> WorkoutSummary? {
        guard let workout else { return nil }
        let signature = ActiveWorkoutSummarySignature(
            workoutID: workout.id,
            sourceSessionID: workout.sourceSessionID,
            workoutName: workout.name,
            unit: workout.unit,
            exercises: workout.exercises.map {
                ActiveWorkoutSummarySignature.ExerciseSignature(
                    id: $0.id,
                    exerciseID: $0.exerciseID,
                    trackingType: $0.trackingType
                )
            },
            workoutSetLogsRevision: repository.workoutSetLogsRevision
        )
        if let cachedSummary, cachedSummarySignature == signature {
            return cachedSummary
        }

        let displayState = displayState
        let logs = activeSetLogIndex(for: workout.id).allLogs.filter { $0.isComplete && !$0.isWarmup }
        let summary = WorkoutSummary(
            id: workout.id,
            sessionID: workout.sourceSessionID ?? workout.id,
            workoutName: workout.name,
            completedExercises: Set(logs.map(\.prescriptionID)).count,
            totalExercises: workout.exercises.count,
            totalSets: displayState.completedWorkingSets,
            totalVolume: displayState.totalVolume,
            bestSet: logs.filter { trackingKind(for: $0, workout: workout) == .weightReps }.max { ($0.weight ?? 0) < ($1.weight ?? 0) }
        )
        cachedSummary = summary
        cachedSummarySignature = signature
        return summary
    }

    private func trackingKind(for set: WorkoutSetLog, workout: ActiveWorkoutState) -> ExerciseTrackingKind {
        guard let exercise = workout.exercises.first(where: { $0.id == set.prescriptionID }) else { return .weightReps }
        let rawTrackingType = exercise.trackingType ??
            MockData.trainingExerciseLibrary.first(where: { $0.id == exercise.exerciseID })?.trackingType
        return ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps")
    }

    private func trackingAwareVolume(for set: WorkoutSetLog, workout: ActiveWorkoutState) -> Double {
        trackingKind(for: set, workout: workout) == .weightReps ? set.volume(in: workout.unit) : 0
    }

    private func scheduleInactivityReminder(for workout: ActiveWorkoutState?) {
        guard let workout else { return }
        SystemWorkoutRestNotificationScheduler.shared.scheduleInactivityReminder(
            at: now().addingTimeInterval(2 * 60 * 60),
            workoutName: workout.name
        )
    }

    private func resetAccountScopedDraftIfNeeded() {
        guard cachedUserID != repository.currentProfile.id else { return }
        cachedUserID = repository.currentProfile.id
        cachedDisplayState = nil
        cachedDisplayStateSignature = nil
        cachedSummary = nil
        cachedSummarySignature = nil
        cachedPreviousWorkoutSetLookup = nil
        cachedPreviousWorkoutSetLookupSignature = nil
        cachedSetLogIndex = nil
        cachedSetLogIndexSignature = nil
        SystemWorkoutRestNotificationScheduler.shared.cancelInactivityReminder()
        repository.clearActiveWorkoutDraft()
    }

    @discardableResult
    func applySetCompletion(
        _ log: WorkoutSetLog,
        isComplete: Bool,
        source: WorkoutSetCompletionSource
    ) -> Bool {
        let shouldTriggerTimer = isComplete && !log.hasTriggeredRestTimer
        var updated = log
        if !isComplete, updated.completionSource == .automatic, source == .manual {
            updated.suppressAutoCompletion = true
        }
        updated.isComplete = isComplete
        updated.performedAt = .now
        updated.completionSource = isComplete ? source : nil
        updated.hasTriggeredRestTimer = isComplete
        repository.updateWorkoutSetLog(updated)
        defer { repository.persistWorkoutSnapshot() }
        let progress = displayState
        if !progress.exercises.isEmpty && progress.completedExercises == progress.exercises.count {
            updateRestTimer(endsAt: nil, exerciseID: nil)
            return false
        }
        return shouldTriggerTimer
    }

    @discardableResult
    func attemptAutomaticCompletion(before log: WorkoutSetLog) -> Bool {
        guard let workout else { return false }
        var previous: WorkoutSetLog?
        for candidate in activeSetLogIndex(for: workout.id).logsByExerciseID[log.prescriptionID] ?? [] {
            guard candidate.setNumber < log.setNumber else { continue }
            if previous?.setNumber ?? 0 < candidate.setNumber {
                previous = candidate
            }
        }
        guard let previous else { return false }
        let exerciseSnapshot = workout.exercises.first { $0.id == previous.prescriptionID }
        let trackingKind = ExerciseTrackingKind(exerciseSnapshot?.trackingType ?? "Weight + Reps")
        guard !previous.isComplete,
              !previous.isWarmup,
              !previous.suppressAutoCompletion,
              let reps = previous.reps, reps > 0 else {
            return false
        }
        if trackingKind.requiresWeight {
            guard let weight = previous.weight, weight >= 0 else { return false }
        }

        return applySetCompletion(previous, isComplete: true, source: .automatic)
    }

    private func activeSetLogIndex(for workoutID: UUID) -> ActiveWorkoutSetLogIndex {
        let signature = ActiveWorkoutSetLogIndexSignature(
            workoutID: workoutID,
            workoutSetLogsRevision: repository.workoutSetLogsRevision
        )
        if let cachedSetLogIndex, cachedSetLogIndexSignature == signature {
            return cachedSetLogIndex
        }

        let allLogs = repository.workoutSetLogs.filter { $0.workoutID == workoutID }
        let index = ActiveWorkoutSetLogIndex(
            allLogs: allLogs,
            logsByExerciseID: Dictionary(grouping: allLogs, by: \.prescriptionID)
                .mapValues { $0.sorted { $0.setNumber < $1.setNumber } }
        )
        cachedSetLogIndex = index
        cachedSetLogIndexSignature = signature
        return index
    }
}
