import Foundation

@MainActor
extension AppState {
    func phase(for week: WorkoutWeek) -> WorkoutPhase? {
        programStore.phases(planID: week.planID).first { $0.id == week.phaseID }
    }

    func weeks(for planID: UUID? = nil) -> [WorkoutWeek] {
        programStore.weeks(planID: planID ?? selectedWorkoutPlanID)
    }

    func sessions(for week: WorkoutWeek) -> [WorkoutSession] {
        programStore.sessions(week: week)
    }

    func prescriptions(for session: WorkoutSession) -> [WorkoutExercisePrescription] {
        programStore.prescriptions(session: session)
    }

    func programWeekPresentation(for week: WorkoutWeek) -> ProgramWeekPresentation {
        return programStore.weekPresentation(
            for: week,
            workoutSetLogs: repository.workoutSetLogs,
            workoutSetLogsRevision: repository.workoutSetLogsRevision,
            completedWorkouts: repository.completedWorkouts,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            catalog: trainingExerciseLibrary,
            accountID: currentProfile.id,
            customTrainingExercisesRevision: repository.customTrainingExercisesRevision
        )
    }

    func setLogs(for prescription: WorkoutExercisePrescription) -> [WorkoutSetLog] {
        repository.workoutSetLogs
            .filter { $0.prescriptionID == prescription.id }
            .sorted { $0.setNumber < $1.setNumber }
    }

    func setLogs(for exercise: WorkoutExerciseSnapshot, workoutID: UUID? = nil) -> [WorkoutSetLog] {
        let targetWorkoutID = workoutID ?? activeWorkout?.id
        if targetWorkoutID == activeWorkoutStore.workout?.id {
            return activeWorkoutStore.setLogs(for: exercise)
        }
        return repository.workoutSetLogs
            .filter { $0.prescriptionID == exercise.id && $0.workoutID == targetWorkoutID }
            .sorted { $0.setNumber < $1.setNumber }
    }

    func previousSetLogsBySetNumber(for exercise: WorkoutExerciseSnapshot, setNumbers: [Int]) -> [Int: WorkoutSetLog] {
        activeWorkoutStore.previousSetLogsBySetNumber(for: exercise, setNumbers: setNumbers)
    }

    @discardableResult
    func startWorkout(_ session: WorkoutSession, historyDate: Date? = nil) -> Bool {
        guard prescriptions(for: session).allSatisfy({ MockData.canWriteExercise($0.exerciseID) }) else {
            accountMessage = "This workout uses exercises that aren’t available for logging in this version."
            return false
        }
        let isFirstWorkout = completedWorkouts.isEmpty
        let week = workoutWeeks.first { $0.id == session.weekID }
        let unit = currentProfile.preferredUnit
        let bodyweight = unit == .kilograms
            ? RankingCalculator.poundsToKilograms(currentProfile.bodyweightPounds)
            : currentProfile.bodyweightPounds
        let started = activeWorkoutStore.startPlanned(
            session: session,
            planID: week?.planID,
            gymID: currentProfile.primaryGymID,
            bodyweight: bodyweight,
            unit: unit,
            historyDate: historyDate
        ) != nil
        if started {
            if historyDate == nil { shareWorkoutStartIfEnabled() }
            if session.outcome != nil {
                programStore.setSessionOutcome(session, outcome: nil)
                Task { await synchronizeWorkoutPlans() }
            }
            Haptics.success()
            if isFirstWorkout { Task { await track(.firstWorkoutStarted) } }
        }
        return started
    }

    @discardableResult
    func startFreestyleWorkoutInstance(historyDate: Date? = nil) -> Bool {
        let isFirstWorkout = completedWorkouts.isEmpty
        let unit = currentProfile.preferredUnit
        let bodyweight = unit == .kilograms
            ? RankingCalculator.poundsToKilograms(currentProfile.bodyweightPounds)
            : currentProfile.bodyweightPounds
        let started = activeWorkoutStore.startFreestyle(
            gymID: currentProfile.primaryGymID,
            bodyweight: bodyweight,
            unit: unit,
            historyDate: historyDate
        ) != nil
        if started {
            if historyDate == nil { shareWorkoutStartIfEnabled() }
            Haptics.success()
            if isFirstWorkout { Task { await track(.firstWorkoutStarted) } }
        }
        return started
    }

    @discardableResult
    func repeatWorkout(_ completedWorkout: CompletedWorkout) -> Bool {
        guard completedWorkout.exercises.allSatisfy({ MockData.canWriteExercise($0.exerciseID) }) else {
            accountMessage = "This workout uses exercises that aren’t available for logging in this version."
            return false
        }
        let unit = currentProfile.preferredUnit
        let bodyweight = unit == .kilograms
            ? RankingCalculator.poundsToKilograms(currentProfile.bodyweightPounds)
            : currentProfile.bodyweightPounds
        let started = activeWorkoutStore.repeatWorkout(
            completedWorkout,
            gymID: currentProfile.primaryGymID,
            bodyweight: bodyweight,
            unit: unit
        ) != nil
        if started {
            shareWorkoutStartIfEnabled()
            Haptics.success()
        }
        return started
    }

    func addExercisesToActiveWorkout(_ exercises: [TrainingExerciseCatalogItem]) {
        guard exercises.allSatisfy({ MockData.canSelectExercise($0.id) }) else { return }
        activeWorkoutStore.addExercises(exercises)
        Haptics.success()
    }

    func removeExerciseFromActiveWorkout(_ exercise: WorkoutExerciseSnapshot) {
        activeWorkoutStore.removeExercise(exercise)
        Haptics.warning()
    }

    @discardableResult
    func updateSourcePlanFromActiveWorkout() -> Bool {
        let updated = activeWorkoutStore.updateSourcePlan()
        updated ? Haptics.success() : Haptics.warning()
        if updated { Task { await synchronizeWorkoutPlans() } }
        return updated
    }

    func pauseActiveWorkout() {
        activeWorkoutStore.pause()
        Haptics.light()
    }

    func resumeActiveWorkout() {
        activeWorkoutStore.resume()
        Haptics.light()
    }

    func discardActiveWorkout() {
        activeWorkoutStore.discard()
        Haptics.warning()
    }

    func updateActiveRestTimer(endsAt: Date?, exerciseID: UUID?) {
        activeWorkoutStore.updateRestTimer(endsAt: endsAt, exerciseID: exerciseID)
    }

    func setActiveWorkoutMachineLoadType(for exerciseID: UUID, type: MachineLoadType) {
        activeWorkoutStore.setMachineLoadType(for: exerciseID, type: type)
    }

    var activeWorkoutCompletedWorkingSetCount: Int {
        activeWorkoutStore.displayState.completedWorkingSets
    }

    func activeWorkoutExerciseProgress(for exercise: WorkoutExerciseSnapshot) -> ActiveWorkoutExerciseProgress {
        activeWorkoutStore.exerciseProgress(for: exercise)
    }

    func activeWorkoutSummary() -> WorkoutSummary? {
        activeWorkoutStore.summary()
    }

    var activeWorkoutFinishReadiness: ActiveWorkoutFinishReadiness {
        activeWorkoutStore.finishReadiness
    }

    @discardableResult
    func finishActiveWorkout(effort: Int, notes: String, at date: Date? = nil, isPublic: Bool = false) -> CompletedWorkout? {
        workoutCompletionError = nil
        let completingUserID = accountSession?.userID
        let previousActiveWorkout = repository.activeWorkout
        let previousSetLogs = repository.workoutSetLogs
        let previousCompletedWorkouts = repository.completedWorkouts
        let previousDeletedIDs = repository.deletedCompletedWorkoutIDs
        let previousUploads = repository.pendingCompletedWorkoutUploads
        let previousAchievements = repository.achievementUnlocks
        var completed = activeWorkoutStore.finish(effort: effort, notes: notes, at: date)
        completed?.isPublic = isPublic
        if let completed {
            if let index = repository.completedWorkouts.firstIndex(where: { $0.id == completed.id }) {
                repository.completedWorkouts[index] = completed
            }
            if isAuthenticated, !isDemoMode {
                let ownerID = currentProfile.id
                do {
                    let payload = try JSONEncoder().encode(completed)
                    workoutSyncStore.enqueueCompletedWorkout(CompletedWorkoutSnapshot(
                        id: completed.id,
                        ownerID: ownerID,
                        payload: payload,
                        completedAt: completed.completedAt
                    ), persist: false)
                } catch {
                    workoutCompletionError = "Could not prepare this workout for sync. Your draft is still available."
                }
            }
            if workoutCompletionError != nil || !repository.persistWorkoutSnapshotReportingError() {
                repository.activeWorkout = previousActiveWorkout
                repository.workoutSetLogs = previousSetLogs
                repository.completedWorkouts = previousCompletedWorkouts
                repository.deletedCompletedWorkoutIDs = previousDeletedIDs
                repository.pendingCompletedWorkoutUploads = previousUploads
                repository.achievementUnlocks = previousAchievements
                workoutCompletionError = workoutCompletionError ?? repository.workoutSaveError
                return nil
            }
            workoutCompletionError = nil
            activeWorkoutStore.finishCommitted()
            Haptics.success()
            if isAuthenticated, !isDemoMode {
                Task { await synchronizeCompletedWorkoutHistory() }
            }
            if let completingUserID {
                Task {
                    await track(
                        .workoutCompleted,
                        userID: completingUserID
                    )
                }
            }
        }
        return completed
    }

    func deleteCompletedWorkout(_ workout: CompletedWorkout) {
        activeWorkoutStore.deleteCompletedWorkout(workout)
        if isAuthenticated, !isDemoMode {
            let ownerID = currentProfile.id
            Task { await workoutSyncStore.synchronizeDeletedCompletedWorkout(id: workout.id, ownerID: ownerID) }
        }
        Haptics.warning()
    }

    func updateCompletedWorkout(_ workout: CompletedWorkout) {
        activeWorkoutStore.updateCompletedWorkout(workout)
        if isAuthenticated, !isDemoMode {
            let ownerID = currentProfile.id
            Task { await enqueueCompletedWorkoutAfterEncoding(workout, ownerID: ownerID) }
        }
        Haptics.success()
    }

    func setCompletedWorkoutPublic(_ workout: CompletedWorkout, isPublic: Bool) async throws {
        var updated = workout
        updated.isPublic = isPublic
        let ownerID = currentProfile.id
        if isAuthenticated && !isDemoMode {
            let workoutToSave = updated
            let payload = try await Task.detached(priority: .utility) { try JSONEncoder().encode(workoutToSave) }.value
            guard currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
            try await workoutSyncStore.saveCompletedWorkoutVisibility(CompletedWorkoutSnapshot(
                id: updated.id, ownerID: ownerID, payload: payload, completedAt: updated.completedAt
            ))
            guard currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        }
        activeWorkoutStore.updateCompletedWorkout(updated)
        Haptics.success()
    }

    private func enqueueCompletedWorkoutAfterEncoding(
        _ workout: CompletedWorkout,
        ownerID: UUID
    ) async {
        let payload = await Task.detached(priority: .utility) {
            try? JSONEncoder().encode(workout)
        }.value
        guard let payload,
              currentProfile.id == ownerID,
              isAuthenticated,
              !isDemoMode else { return }
        workoutSyncStore.enqueueCompletedWorkout(CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: ownerID,
            payload: payload,
            completedAt: workout.completedAt
        ))
        await synchronizeCompletedWorkoutHistory()
    }

    func setAutomaticVideoPRSubmission(_ enabled: Bool) {
        workoutPRSubmissionStore.setAutomaticSubmissionEnabled(enabled)
    }

    func setMissedWorkoutRemindersEnabled(_ enabled: Bool) {
        workoutPRSubmissionStore.setMissedWorkoutRemindersEnabled(enabled)
        refreshWorkoutDayReminders()
    }

    func setWorkoutDayRemindersEnabled(_ enabled: Bool) {
        workoutPRSubmissionStore.setWorkoutDayRemindersEnabled(enabled)
        refreshWorkoutDayReminders()
    }

    func setAdaptiveRestTimerEnabled(_ enabled: Bool) {
        activeWorkoutStore.setAdaptiveRestTimerEnabled(enabled)
    }

    func setDefaultRestTimerEnabled(_ enabled: Bool) {
        activeWorkoutStore.setDefaultRestTimerEnabled(enabled)
    }

    func resetDemoData() {
        guard isDemoMode else { return }
        Haptics.warning()
        profilePhotoStore.removeNamespace(.demo)
        repository.reset()
    }

    func searchExercises(
        query: String,
        filters: ExerciseLibraryFilterSelection? = nil,
        excludingIDs: Set<String> = []
    ) -> [ExerciseSearchResult] {
        exerciseLibraryStore.search(query: query, filters: filters, excludingIDs: excludingIDs)
    }

    func exerciseLibraryPresentation(
        query: String,
        filters: ExerciseLibraryFilterSelection? = nil
    ) -> ExerciseLibraryPresentation {
        exerciseLibraryStore.searchPresentation(query: query, filters: filters)
    }

    func substitutionRecommendations(
        for exercise: TrainingExerciseCatalogItem,
        equipmentFilter: Set<String> = [],
        limit: Int = 8
    ) -> [ExerciseSubstitutionRecommendation] {
        exerciseLibraryStore.substitutionRecommendations(
            for: exercise,
            equipmentFilter: equipmentFilter,
            limit: limit
        )
    }

    @discardableResult
    func moveActiveWorkoutExercise(_ exercise: WorkoutExerciseSnapshot, direction: Int) -> Bool {
        let moved = activeWorkoutStore.moveExercise(exercise, direction: direction)
        if moved { Haptics.light() }
        return moved
    }

    @discardableResult
    func reorderActiveWorkout(exerciseIDs: [UUID]) -> Bool {
        let reordered = activeWorkoutStore.reorderExercises(exerciseIDs)
        if reordered { Haptics.light() }
        return reordered
    }

    func setAutomaticRestTimerEnabledForActiveWorkout(_ enabled: Bool) {
        activeWorkoutStore.setAutomaticRestTimerEnabled(enabled)
    }

    func setActiveWorkoutRestTime(for exerciseID: UUID, seconds: Int) {
        activeWorkoutStore.setRestTime(for: exerciseID, seconds: seconds)
    }

    @discardableResult
    func substituteActiveWorkoutExercise(
        _ exercise: WorkoutExerciseSnapshot,
        with substitute: TrainingExerciseCatalogItem
    ) -> WorkoutExerciseSnapshot? {
        guard MockData.canSelectExercise(substitute.id) else { return nil }
        let updated = activeWorkoutStore.substituteExercise(exercise, with: substitute)
        if updated != nil { Haptics.success() }
        return updated
    }

    @discardableResult
    func applyWorkoutSetCompletion(
        _ log: WorkoutSetLog,
        isComplete: Bool,
        source: WorkoutSetCompletionSource
    ) -> Bool {
        activeWorkoutStore.applySetCompletion(log, isComplete: isComplete, source: source)
    }

    @discardableResult
    func attemptAutomaticCompletion(before log: WorkoutSetLog) -> Bool {
        activeWorkoutStore.attemptAutomaticCompletion(before: log)
    }

    func activeWorkoutPRCandidates(at date: Date? = nil) -> [WorkoutPRCandidate] {
        activeWorkoutStore.prCandidates(existingLifts: currentUserLifts, liftsRevision: repository.liftsRevision, at: date)
    }

    func submitVideoBackedPRs(for workout: CompletedWorkout, videoURLsBySetID: [UUID: URL], selectedSetIDs: Set<UUID>? = nil) async {
        let ownerID = currentProfile.id
        await workoutPRSubmissionStore.submitVideoBackedPRs(
            for: workout,
            videoURLsBySetID: videoURLsBySetID,
            existingLifts: currentUserLifts,
            selectedSetIDs: selectedSetIDs
        )
        for pending in workoutPRSubmissionStore.pendingSubmissions
        where pending.candidate.completedWorkoutID == workout.id && pending.state == .submitted {
            if let liftID = pending.submissionID {
                shareTopLiftIfEnabled(liftID: liftID, ownerID: ownerID)
            }
        }
    }

    func retryFailedWorkoutPRSubmissions() async {
        let ownerID = currentProfile.id
        let retryIDs = Set(workoutPRSubmissionStore.pendingSubmissions.filter(\.canRetry).map(\.id))
        await workoutPRSubmissionStore.retryFailedSubmissions()
        for pending in workoutPRSubmissionStore.pendingSubmissions where retryIDs.contains(pending.id) && pending.state == .submitted {
            if let liftID = pending.submissionID {
                shareTopLiftIfEnabled(liftID: liftID, ownerID: ownerID)
            }
        }
    }

    func persistWorkoutVideo(_ data: Data, fileExtension: String = "mov") async throws -> URL {
        try await workoutPRSubmissionStore.persistVideo(data, fileExtension: fileExtension)
    }

    func persistWorkoutVideo(from sourceURL: URL, fileExtension: String = "mov") async throws -> URL {
        try await workoutPRSubmissionStore.persistVideo(from: sourceURL, fileExtension: fileExtension)
    }

}
