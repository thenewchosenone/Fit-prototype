import Foundation

@MainActor
protocol WorkoutPRLiftSubmitting: AnyObject {
    func stagedWorkoutPRVideos() -> [StagedWorkoutPRVideo]
    func resumeWorkoutPRVideo(submissionID: UUID, candidate: WorkoutPRCandidate, videoURL: URL?) async throws
    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?
    ) async -> LiftSubmission?
    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?,
        reservedSubmissionID: UUID
    ) async -> LiftSubmission?
}

extension WorkoutPRLiftSubmitting {
    func stagedWorkoutPRVideos() -> [StagedWorkoutPRVideo] { [] }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?,
        reservedSubmissionID: UUID
    ) async -> LiftSubmission? {
        await submitWorkoutPR(candidate: candidate, exercise: exercise, workout: workout, profile: profile, videoURL: videoURL)
    }
}

@MainActor
final class WorkoutPRSubmissionStore {
    private let repository: any WorkoutPRSubmissionRepository
    private let liftSubmitter: any WorkoutPRLiftSubmitting
    private let videoStore: any WorkoutVideoStoring
    private let exercise: (String) -> Exercise?
    private let now: () -> Date
    private let makeID: () -> UUID
    private var cachedUserID: UUID
    private var accountGeneration = UUID()

    init(
        repository: any WorkoutPRSubmissionRepository,
        liftSubmitter: any WorkoutPRLiftSubmitting,
        videoStore: any WorkoutVideoStoring = LocalWorkoutVideoStore(),
        exercise: @escaping (String) -> Exercise?,
        now: @escaping () -> Date = { .now },
        makeID: @escaping () -> UUID = { UUID() }
    ) {
        self.repository = repository
        self.liftSubmitter = liftSubmitter
        self.videoStore = videoStore
        self.exercise = exercise
        self.now = now
        self.makeID = makeID
        self.cachedUserID = repository.currentProfile.id
        pruneLocalVideos()
    }

    var pendingSubmissions: [PendingWorkoutPRSubmission] {
        resetAccountScopedQueueIfNeeded()
        return pendingSubmissions(including: liftSubmitter.stagedWorkoutPRVideos())
    }

    private func pendingSubmissions(including staged: [StagedWorkoutPRVideo]) -> [PendingWorkoutPRSubmission] {
        var pending = repository.pendingWorkoutPRSubmissions
        for attempt in staged.reversed() {
            guard let workout = repository.completedWorkouts.first(where: { $0.id == attempt.candidate.completedWorkoutID }),
                  workout.sets.contains(where: { $0.id == attempt.candidate.setID }),
                  !pending.contains(where: { sameSet($0.candidate, attempt.candidate) }) else { continue }
            let complete = attempt.videoWasConfirmed && workout.linkedSubmissionIDs.contains(attempt.liftID)
            pending.append(PendingWorkoutPRSubmission(
                id: attempt.liftID, candidate: attempt.candidate, localVideoURL: nil,
                state: complete ? .submitted : .pending, attemptCount: 1, lastError: nil,
                submissionID: attempt.liftWasConfirmed ? attempt.liftID : nil, updatedAt: attempt.createdAt,
                reservedSubmissionID: attempt.liftID
            ))
        }
        return pending.filter { entry in
            guard entry.canRetry else { return true }
            return repository.completedWorkouts.first { $0.id == entry.candidate.completedWorkoutID }?
                .sets.contains { $0.id == entry.candidate.setID && $0.isPrivate != true } == true
        }
    }

    private func sameSet(_ lhs: WorkoutPRCandidate, _ rhs: WorkoutPRCandidate) -> Bool {
        lhs.completedWorkoutID == rhs.completedWorkoutID && lhs.setID == rhs.setID
    }

    var preferences: WorkoutPreferences {
        resetAccountScopedQueueIfNeeded()
        return repository.workoutPreferences
    }

    func setAutomaticSubmissionEnabled(_ enabled: Bool) {
        repository.workoutPreferences.automaticallySubmitVideoBackedPRs = enabled
        repository.workoutPreferences.didExplainAutomaticPRs = true
        repository.persistWorkoutSnapshotWithoutBlockingUI()
    }

    func setMissedWorkoutRemindersEnabled(_ enabled: Bool) {
        resetAccountScopedQueueIfNeeded()
        repository.workoutPreferences.missedWorkoutRemindersEnabled = enabled
        repository.persistWorkoutSnapshotWithoutBlockingUI()
    }

    func setWorkoutDayRemindersEnabled(_ enabled: Bool) {
        resetAccountScopedQueueIfNeeded()
        repository.workoutPreferences.workoutDayRemindersEnabled = enabled
        repository.persistWorkoutSnapshotWithoutBlockingUI()
    }

    func candidates(
        for workout: CompletedWorkout,
        existingLifts: [LiftSubmission]
    ) -> [WorkoutPRCandidate] {
        WorkoutPRDetector.candidates(
            workoutID: workout.id,
            exercises: workout.exercises,
            sets: workout.sets,
            existingLifts: existingLifts,
            completedWorkouts: repository.completedWorkouts,
            excludingCompletedWorkoutID: workout.id,
            before: workout.completedAt
        )
    }

    func submitVideoBackedPRs(
        for workout: CompletedWorkout,
        videoURLsBySetID: [UUID: URL],
        existingLifts: [LiftSubmission],
        selectedSetIDs: Set<UUID>? = nil
    ) async {
        resetAccountScopedQueueIfNeeded()
        let ownerID = repository.currentProfile.id
        guard selectedSetIDs != nil || preferences.automaticallySubmitVideoBackedPRs else { return }
        let generation = accountGeneration
        for candidate in candidates(for: workout, existingLifts: existingLifts) {
            guard repository.currentProfile.id == ownerID, accountGeneration == generation, !Task.isCancelled else { return }
            if let selectedSetIDs, !selectedSetIDs.contains(candidate.setID) { continue }
            await submit(candidate, workout: workout, videoURL: videoURLsBySetID[candidate.setID])
        }
    }

    func retryFailedSubmissions() async {
        let ownerID = repository.currentProfile.id
        let retryable = pendingSubmissions.filter(\.canRetry)
        let generation = accountGeneration
        for pending in retryable {
            guard repository.currentProfile.id == ownerID, accountGeneration == generation, !Task.isCancelled else { return }
            guard let workout = repository.completedWorkouts.first(where: {
                $0.id == pending.candidate.completedWorkoutID
            }) else { continue }
            await submit(pending.candidate, workout: workout, videoURL: pending.localVideoURL)
        }
    }

    func persistVideo(_ data: Data, fileExtension: String = "mov") async throws -> URL {
        try await videoStore.save(data, fileExtension: fileExtension)
    }

    func persistVideo(from sourceURL: URL, fileExtension: String = "mov") async throws -> URL {
        try await videoStore.save(from: sourceURL, fileExtension: fileExtension)
    }

    func clearAccountScopedMedia() {
        accountGeneration = UUID()
        repository.pendingWorkoutPRSubmissions.compactMap(\.localVideoURL).forEach { videoStore.remove($0) }
        videoStore.prune(retaining: [], olderThan: .distantFuture)
    }

    private func submit(
        _ candidate: WorkoutPRCandidate,
        workout: CompletedWorkout,
        videoURL: URL?
    ) async {
        guard workout.sets.contains(where: { $0.id == candidate.setID && $0.isPrivate != true }) else { return }
        resetAccountScopedQueueIfNeeded()
        let userID = repository.currentProfile.id
        let generation = accountGeneration
        let staged = liftSubmitter.stagedWorkoutPRVideos()
        let existing = pendingSubmissions(including: staged).first { sameSet($0.candidate, candidate) }
        if existing?.state == .submitted || existing?.state == .uploading { return }
        var pending = existing ??
            PendingWorkoutPRSubmission(
                id: makeID(),
                candidate: candidate,
                localVideoURL: videoURL,
                state: .pending,
                attemptCount: 0,
                lastError: nil,
                submissionID: nil,
                updatedAt: now()
            )
        // Older attempts may already have written a lift with an identifier that was
        // never saved locally. Keep the file and require reconciliation of that lift.
        if pending.submissionID == nil, pending.reservedSubmissionID == nil {
            guard pending.attemptCount == 0 else {
                pending.state = .failed
                pending.lastError = "The previous lift could not be confirmed. Check your submission history."
                repository.upsertPendingPRSubmission(pending)
                repository.persistWorkoutSnapshot()
                return
            }
            pending.reservedSubmissionID = pending.id
        }
        let videoURL = pending.localVideoURL ?? (pending.attemptCount == 0 ? videoURL : nil)
        let expectsVideo = videoURL != nil || staged.contains { $0.liftID == pending.reservedSubmissionID }
        pending.state = .uploading
        pending.localVideoURL = videoURL
        pending.attemptCount += 1
        pending.lastError = nil
        pending.updatedAt = now()
        repository.upsertPendingPRSubmission(pending)
        guard repository.persistWorkoutSnapshotReportingError() else {
            pending.state = .failed
            pending.lastError = "Could not save this attempt on this device. Try again before submitting."
            repository.upsertPendingPRSubmission(pending)
            return
        }

        if let submissionID = pending.submissionID {
            do {
                try await liftSubmitter.resumeWorkoutPRVideo(submissionID: submissionID, candidate: candidate, videoURL: videoURL)
                guard isCurrentAttempt(pending, ownerID: userID, generation: generation) else { return }
                pending.state = .submitted
                pending.lastError = nil
                pending.localVideoURL = nil
                repository.linkSubmission(submissionID, to: workout.id)
                if let videoURL { videoStore.remove(videoURL) }
            } catch {
                guard isCurrentAttempt(pending, ownerID: userID, generation: generation) else { return }
                pending.state = .failed
                pending.lastError = (error as? LiftVideoAttachmentError)?.errorDescription
                    ?? "Your lift is saved. Check workout sync and set privacy before retrying the video."
            }
            pending.updatedAt = now()
            repository.upsertPendingPRSubmission(pending)
            repository.persistWorkoutSnapshot()
            return
        }

        guard let rankingExercise = exercise(candidate.rankingExerciseID),
              let reservedSubmissionID = pending.reservedSubmissionID else {
            pending.state = .failed
            pending.lastError = "The exercise is no longer eligible for ranking."
            pending.updatedAt = now()
            repository.upsertPendingPRSubmission(pending)
            return
        }

        let submission = await liftSubmitter.submitWorkoutPR(
            candidate: candidate,
            exercise: rankingExercise,
            workout: workout,
            profile: repository.currentProfile,
            videoURL: videoURL,
            reservedSubmissionID: reservedSubmissionID
        )
        guard isCurrentAttempt(pending, ownerID: userID, generation: generation) else { return }
        if let submission, submission.userID == userID {
            pending.submissionID = submission.id
            repository.linkSubmission(submission.id, to: workout.id)
            if expectsVideo && submission.videoAssetID == nil {
                pending.state = .failed
                pending.lastError = submission.hasUnavailableStatus
                    ? LiftVideoAttachmentError.unconfirmed.errorDescription
                    : "Your lift is saved, but its video still needs to upload. Try again."
            } else {
                pending.state = .submitted
                pending.lastError = nil
                pending.localVideoURL = nil
                if let videoURL { videoStore.remove(videoURL) }
            }
        } else {
            pending.state = .failed
            pending.lastError = "Sharing paused. Check workout sync and set privacy before retrying."
        }
        pending.updatedAt = now()
        repository.upsertPendingPRSubmission(pending)
        repository.persistWorkoutSnapshot()
    }

    private func isCurrentAttempt(_ attempt: PendingWorkoutPRSubmission, ownerID: UUID, generation: UUID) -> Bool {
        guard accountGeneration == generation else { return false }
        resetAccountScopedQueueIfNeeded()
        return repository.currentProfile.id == ownerID && cachedUserID == ownerID
            && repository.pendingWorkoutPRSubmissions.contains {
                $0.id == attempt.id && $0.attemptCount == attempt.attemptCount && $0.state == .uploading
            }
    }

    private func resetAccountScopedQueueIfNeeded() {
        guard cachedUserID != repository.currentProfile.id else { return }
        clearAccountScopedMedia()
        cachedUserID = repository.currentProfile.id
        repository.clearPendingPRSubmissions()
        repository.workoutPreferences = WorkoutPreferences()
        repository.persistWorkoutSnapshotWithoutBlockingUI()
    }

    private func pruneLocalVideos() {
        for var pending in repository.pendingWorkoutPRSubmissions where pending.state == .uploading {
            pending.state = .failed
            pending.lastError = "The previous upload was interrupted. It is available to retry."
            pending.updatedAt = now()
            repository.upsertPendingPRSubmission(pending)
        }
        let retryCutoff = now().addingTimeInterval(-30 * 24 * 60 * 60)
        let expired = repository.pendingWorkoutPRSubmissions.filter {
            $0.state != .submitted && $0.updatedAt < retryCutoff
        }
        expired.compactMap(\.localVideoURL).forEach { videoStore.remove($0) }
        repository.pendingWorkoutPRSubmissions
            .filter { $0.state == .submitted }
            .compactMap(\.localVideoURL)
            .forEach { videoStore.remove($0) }
        if !expired.isEmpty {
            repository.removePendingPRSubmissions(ids: Set(expired.map(\.id)))
        }
        let retained = Set(repository.pendingWorkoutPRSubmissions.compactMap {
            $0.state == .pending || $0.state == .failed ? $0.localVideoURL : nil
        })
        videoStore.prune(retaining: retained, olderThan: now().addingTimeInterval(-24 * 60 * 60))
    }
}
