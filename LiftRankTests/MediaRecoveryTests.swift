import XCTest
import Supabase
@testable import LiftRank

final class MediaRecoveryTests: XCTestCase {
    func testNewVideoMustHavePositiveFiniteDuration() {
        XCTAssertFalse(LiftVideoPolicy.allows(duration: 0))
        XCTAssertFalse(LiftVideoPolicy.allows(duration: -0.001))
        XCTAssertFalse(LiftVideoPolicy.allows(duration: .nan))
        XCTAssertTrue(LiftVideoPolicy.allows(duration: 0.001))
        XCTAssertTrue(LiftVideoPolicy.allows(duration: 30))
    }

    @MainActor
    func testInterruptedStorageAcknowledgementRecoversTheSameAsset() async throws {
        try await verifyRecovery(remoteObjectExists: true)
    }

    @MainActor
    func testInterruptedUploadReusesThePathWhenTheObjectIsMissing() async throws {
        try await verifyRecovery(remoteObjectExists: false)
    }

    @MainActor
    func testProofDraftSurvivesLostLiftInsertReceiptAndRequiresExactServerRecord() async throws {
        try await verifyStagedLiftRecovery(fromWorkoutQueue: false)
    }

    @MainActor
    func testPRRecoverySurvivesLostReceiptAndOwnerSwitchAfterOriginalVideoIsRemoved() async throws {
        try await verifyStagedLiftRecovery(fromWorkoutQueue: true)
    }

    @MainActor
    private func verifyStagedLiftRecovery(fromWorkoutQueue: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let owner = repository.currentProfile
        let ownerID = owner.id
        let liftID = UUID()
        let client = try recoveryClient(ownerID: ownerID)
        let source = try await copyFixtureVideo(to: root)
        let wire = RecoveryWire(
            ownerID: ownerID, liftID: liftID, data: try Data(contentsOf: source),
            objectExists: false, loseFirstUpload: false
        )
        func makeMediaService() -> SupabaseMediaUploadService {
            SupabaseMediaUploadService(
                client: client,
                fetch: { try await wire.finalize($0) },
                storageSession: StorageHTTPSession(
                    fetch: { try await wire.storage($0) },
                    upload: { _, _ in throw LiftRankServiceError.configurationMissing }
                ),
                recoveryRoot: root
            )
        }
        let media = makeMediaService()
        let lifts = RecoveryLiftService()
        lifts.afterInsert = { submitted in
            let staged = try XCTUnwrap(media.stagedLiftVideo(ownerID: ownerID, liftID: liftID))
            XCTAssertEqual(staged.submission, submitted)
            XCTAssertFalse(staged.liftWasConfirmed)
            throw URLError(.timedOut)
        }
        let initial = CompetitionStore(
            repository: repository, liftService: lifts, mediaUploadService: media,
            prepareForPRSharing: { _, owner in
                XCTAssertEqual(owner, ownerID)
                XCTAssertNotNil(try? media.stagedLiftVideo(ownerID: ownerID, liftID: liftID))
                return true
            }
        )
        let workout = proofWorkout()
        if fromWorkoutQueue {
            repository.joinedGymIDs = [owner.primaryGymID]
            repository.completedWorkouts = [workout]
            let queue = WorkoutPRSubmissionStore(
                repository: repository, liftSubmitter: initial,
                exercise: { id in MockData.exercises.first { $0.id == id } }, makeID: { liftID }
            )
            let setID = try XCTUnwrap(workout.sets.first?.id)
            await queue.submitVideoBackedPRs(
                for: workout, videoURLsBySetID: [setID: source], existingLifts: [], selectedSetIDs: [setID]
            )
            XCTAssertEqual(queue.pendingSubmissions.first?.state, .failed)
            XCTAssertNil(queue.pendingSubmissions.first?.submissionID)
            queue.clearAccountScopedMedia()
            repository.clearLocalUserData()
        } else {
            let outcome = await initial.submitLift(
                exercise: MockData.exercises[0], weight: 123.45, unit: .kilograms, reps: 1,
                isActual: true, bodyweight: 195, date: .now, gymID: nil, equipment: .raw,
                visibility: .privateLift, videoURL: source, caption: "Kept verbatim",
                requestVerification: true, reservedSubmissionID: liftID
            )
            XCTAssertNil(outcome)
        }
        XCTAssertEqual(lifts.insertions, [liftID])
        XCTAssertEqual(lifts.manualInsertions, fromWorkoutQueue ? [] : [liftID])
        let saved = try XCTUnwrap(lifts.saved)
        XCTAssertEqual(media.pendingLiftVideos(ownerID: ownerID).map(\.id), fromWorkoutQueue ? [] : [liftID])
        try FileManager.default.removeItem(at: source)
        let reopened = CompetitionStore(repository: repository, liftService: lifts, mediaUploadService: makeMediaService())
        let queue = WorkoutPRSubmissionStore(
            repository: repository, liftSubmitter: reopened,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            now: { Date.now.addingTimeInterval(31 * 24 * 60 * 60) }
        )
        if fromWorkoutQueue {
            repository.currentProfile.id = UUID()
            repository.completedWorkouts = [workout]
            XCTAssertTrue(queue.pendingSubmissions.isEmpty)
            await queue.retryFailedSubmissions()
            XCTAssertTrue(repository.completedWorkouts[0].linkedSubmissionIDs.isEmpty)
            XCTAssertEqual(lifts.insertions, [liftID])
            let callsFromOtherOwner = await wire.requestCount
            XCTAssertEqual(callsFromOtherOwner, 0)

            queue.clearAccountScopedMedia()
            repository.clearLocalUserData()
            repository.currentProfile = owner
            repository.completedWorkouts = [workout]
            XCTAssertTrue(repository.pendingWorkoutPRSubmissions.isEmpty)
            XCTAssertEqual(queue.pendingSubmissions.filter(\.canRetry).map(\.reservedSubmissionID), [liftID])
            XCTAssertNil(queue.pendingSubmissions.first?.localVideoURL)
        }
        lifts.saved?.caption = "Different receipt"
        do {
            _ = try await reopened.resumeLiftVideo(submissionID: liftID, canInsertUnconfirmedLift: true)
            XCTFail("A different receipt must never receive the video.")
        } catch {
            let uploadCalls = await wire.requestCount
            XCTAssertEqual(uploadCalls, 0)
        }
        lifts.saved = saved
        let recovered: LiftSubmission
        if fromWorkoutQueue {
            lifts.shareable = false
            await queue.retryFailedSubmissions()
            XCTAssertEqual(queue.pendingSubmissions.first?.state, .failed)
            XCTAssertTrue(repository.completedWorkouts[0].linkedSubmissionIDs.isEmpty)
            let blockedCalls = await wire.requestCount
            XCTAssertEqual(blockedCalls, 0)
            lifts.shareable = true
            await queue.retryFailedSubmissions()
            XCTAssertEqual(queue.pendingSubmissions.first?.state, .submitted)
            XCTAssertEqual(repository.completedWorkouts.first?.linkedSubmissionIDs, [liftID])
            recovered = try XCTUnwrap(repository.lifts.first { $0.id == liftID })
            await queue.retryFailedSubmissions()
            XCTAssertEqual(lifts.insertions, [liftID])
            let uploadedPaths = await wire.postedPaths
            XCTAssertEqual(uploadedPaths.count, 1)
        } else {
            recovered = try await reopened.resumeLiftVideo(submissionID: liftID, canInsertUnconfirmedLift: true)
        }
        XCTAssertEqual(recovered.id, liftID)
        XCTAssertEqual(recovered.caption, saved.caption)
        XCTAssertNotNil(recovered.videoAssetID)
        XCTAssertEqual(lifts.insertions, [liftID])
    }

    @MainActor
    func testPRSubmissionDoesNotDispatchWithoutADurableReservation() async throws {
        let persistence = RecoveryWorkoutPersistence()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        repository.joinedGymIDs = [repository.currentProfile.primaryGymID]
        let lifts = RecoveryLiftService()
        let submitter = CompetitionStore(repository: repository, liftService: lifts)
        let reservation = UUID()
        let store = WorkoutPRSubmissionStore(
            repository: repository, liftSubmitter: submitter,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            makeID: { reservation }
        )
        let workout = proofWorkout()
        let setID = try XCTUnwrap(workout.sets.first?.id)
        repository.completedWorkouts = [workout]
        persistence.shouldFail = true
        await store.submitVideoBackedPRs(for: workout, videoURLsBySetID: [:], existingLifts: [], selectedSetIDs: [setID])
        XCTAssertTrue(lifts.insertions.isEmpty)
        let failed = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.reservedSubmissionID, reservation)
        XCTAssertNil(persistence.snapshot?.pendingPRSubmissions.first)

        persistence.shouldFail = false
        lifts.afterInsert = { submission in
            XCTAssertEqual(persistence.snapshot?.pendingPRSubmissions.first?.reservedSubmissionID, submission.id)
        }
        await store.retryFailedSubmissions()
        XCTAssertEqual(lifts.insertions, [reservation])
        XCTAssertTrue(lifts.manualInsertions.isEmpty)
        XCTAssertEqual(repository.completedWorkouts.first?.linkedSubmissionIDs, [reservation])
    }

    @MainActor
    func testConfirmedLegacyWorkoutPRVideoRetryRequiresServerBinding() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = proofWorkout()
        repository.completedWorkouts = [workout]
        let candidate = try XCTUnwrap(WorkoutPRDetector.candidates(
            workoutID: workout.id, exercises: workout.exercises, sets: workout.sets, existingLifts: [],
            completedWorkouts: [workout], excludingCompletedWorkoutID: workout.id, before: workout.completedAt
        ).first)
        let owner = repository.currentProfile.id
        let liftID = UUID()
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        try Data([1]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let lifts = RecoveryLiftService()
        let client = try recoveryClient(ownerID: owner)
        let wire = RecoveryWire(ownerID: owner, liftID: liftID, data: Data(), objectExists: false)
        let media = SupabaseMediaUploadService(
            client: client, fetch: { try await wire.finalize($0) },
            storageSession: StorageHTTPSession(
                fetch: { try await wire.storage($0) },
                upload: { _, _ in throw LiftRankServiceError.configurationMissing }
            ),
            recoveryRoot: source.deletingLastPathComponent()
        )
        let store = CompetitionStore(repository: repository, liftService: lifts, mediaUploadService: media)
        let exercise = try XCTUnwrap(MockData.exercises.first { $0.id == candidate.rankingExerciseID })
        lifts.saved = try XCTUnwrap(store.makeSubmission(
            exercise: exercise, weight: candidate.weight, unit: candidate.unit, reps: candidate.repetitions,
            isActual: true, bodyweight: 195, date: workout.completedAt, gymID: nil, equipment: .raw,
            visibility: .publicLift, videoURL: nil, caption: "Legacy PR", requestVerification: false,
            reservedSubmissionID: liftID
        ))
        repository.upsertPendingPRSubmission(PendingWorkoutPRSubmission(
            id: liftID, candidate: candidate, localVideoURL: source, state: .failed,
            attemptCount: 1, lastError: nil, submissionID: liftID, updatedAt: .now
        ))
        let queue = WorkoutPRSubmissionStore(repository: repository, liftSubmitter: store, exercise: { _ in exercise })
        await queue.retryFailedSubmissions()
        XCTAssertEqual(lifts.bindingChecks, [liftID])
        XCTAssertTrue(lifts.insertions.isEmpty)
        XCTAssertEqual(queue.pendingSubmissions.first?.state, .failed)
        XCTAssertEqual(queue.pendingSubmissions.first?.localVideoURL, source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        do {
            _ = try await store.resumeLiftVideo(submissionID: liftID, localURL: source, canInsertUnconfirmedLift: true)
            XCTFail("The general lift retry must also require a workout binding.")
        } catch LiftRankServiceError.permissionDenied {
            XCTAssertEqual(lifts.bindingChecks, [liftID, liftID])
        }
        let requestCount = await wire.requestCount
        XCTAssertEqual(requestCount, 0)
    }

    @MainActor
    func testWorkoutPRPublicationSendsSourceAndReconcilesWithExplicitNull() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = proofWorkout()
        let candidate = try XCTUnwrap(WorkoutPRDetector.candidates(
            workoutID: workout.id, exercises: workout.exercises, sets: workout.sets, existingLifts: [],
            completedWorkouts: [workout], excludingCompletedWorkoutID: workout.id, before: workout.completedAt
        ).first)
        let store = CompetitionStore(repository: repository)
        let ownerID = repository.currentProfile.id
        let exercise = try XCTUnwrap(MockData.exercises.first { $0.id == candidate.rankingExerciseID })
        let submission = try XCTUnwrap(store.makeSubmission(
            exercise: exercise, weight: candidate.weight, unit: candidate.unit, reps: candidate.repetitions,
            isActual: true, bodyweight: 195, date: workout.completedAt, gymID: nil, equipment: .raw,
            visibility: .publicLift, videoURL: nil, caption: "Workout PR", requestVerification: false
        ))
        let liftID = submission.id
        let client = try recoveryClient(ownerID: ownerID)
        let timestamp = "2026-12-01T12:00:00Z"
        let assetID = UUID()
        for (draft, expectedAssetID) in [(Optional(submission), nil), (nil, nil), (nil, Optional(assetID))] {
            let expectsInsert = draft != nil
            let service = SupabaseLiftService(client: client) { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-recovery-owner")
                let url = try XCTUnwrap(request.url)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                if url.lastPathComponent == "get_playable_lift_media_ids" {
                    let asset = try XCTUnwrap(expectedAssetID)
                    return (try JSONSerialization.data(withJSONObject: [asset.uuidString]), response)
                }
                if request.httpMethod == "POST" {
                    XCTAssertEqual(url.lastPathComponent, "publish_workout_pr_v1")
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                    XCTAssertEqual((body["target_lift_id"] as? String).flatMap(UUID.init(uuidString:)), liftID)
                    XCTAssertEqual((body["target_workout_id"] as? String).flatMap(UUID.init(uuidString:)), workout.id)
                    XCTAssertEqual((body["target_set_id"] as? String).flatMap(UUID.init(uuidString:)), candidate.setID)
                    XCTAssertEqual((body["expected_exercise_snapshot_id"] as? String).flatMap(UUID.init(uuidString:)), candidate.exerciseSnapshotID)
                    XCTAssertEqual(body["expected_exercise_name"] as? String, candidate.exerciseName)
                    XCTAssertEqual((body["expected_current_asset_id"] as? String).flatMap(UUID.init(uuidString:)), expectedAssetID)
                    if expectsInsert {
                        let payload = try XCTUnwrap(body["submission"] as? [String: Any])
                        XCTAssertEqual(payload["exercise_id"] as? String, "barbell-bench-press")
                        XCTAssertEqual(payload["weight"] as? Double, candidate.weight)
                        XCTAssertEqual(payload["visibility"] as? String, LiftVisibility.publicLift.rawValue)
                        XCTAssertNotNil(payload["performed_at"] as? String)
                    } else {
                        XCTAssertTrue(body["submission"] is NSNull)
                    }
                    return (try JSONSerialization.data(withJSONObject: liftID.uuidString, options: .fragmentsAllowed), response)
                }
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(url.lastPathComponent, "lift_submissions")
                let select = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "select" }
                XCTAssertEqual(select?.value, CompetitiveLiftDTO.readableColumns)
                var row: [String: Any] = [
                    "id": liftID.uuidString, "user_id": ownerID.uuidString, "exercise_id": "barbell-bench-press",
                    "weight": candidate.weight, "unit": "lb", "reps": candidate.repetitions,
                    "visibility": LiftVisibility.publicLift.rawValue, "verification": "Self Reported", "caption": "Workout PR",
                    "performed_at": timestamp, "created_at": timestamp, "updated_at": timestamp,
                    "repetitions": candidate.repetitions, "is_actual_one_rep_max": true, "weight_per_hand": false,
                    "evidence_status": "self_reported", "moderation_status": "clear"
                ]
                if let expectedAssetID { row["video_asset_id"] = expectedAssetID.uuidString }
                return (try JSONSerialization.data(withJSONObject: [row]), response)
            }
            let saved = try await service.publishWorkoutPR(
                candidate, submissionID: liftID, ownerID: ownerID, submission: draft, expectedCurrentAssetID: expectedAssetID
            )
            XCTAssertEqual(saved.id, liftID)
            XCTAssertEqual(saved.userID, ownerID)
            XCTAssertEqual(saved.videoAssetID, expectedAssetID)
        }
    }

    @MainActor
    func testWorkoutPRCanConfirmOnlyTheAlreadyAttachedProofAfterPrivacyChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.joinedGymIDs = [repository.currentProfile.primaryGymID]
        let workout = proofWorkout()
        repository.completedWorkouts = [workout]
        let setID = try XCTUnwrap(workout.sets.first?.id)
        let ownerID = repository.currentProfile.id
        let liftID = UUID()
        let source = try await copyFixtureVideo(to: root)
        let wire = RecoveryWire(
            ownerID: ownerID, liftID: liftID, data: try Data(contentsOf: source), objectExists: true, loseFirstUpload: false
        )
        await wire.setFinalizationRepliesAvailable(false)
        let lifts = RecoveryLiftService()
        let media = SupabaseMediaUploadService(
            client: try recoveryClient(ownerID: ownerID), fetch: { try await wire.finalize($0) },
            storageSession: StorageHTTPSession(
                fetch: { try await wire.storage($0) },
                upload: { _, _ in throw LiftRankServiceError.configurationMissing }
            ),
            recoveryRoot: root
        )
        var syncCalls = 0
        let store = CompetitionStore(repository: repository, liftService: lifts, mediaUploadService: media,
                                     prepareForPRSharing: { _, _ in syncCalls += 1; return true })
        let queue = WorkoutPRSubmissionStore(repository: repository, liftSubmitter: store, exercise: { id in
            MockData.exercises.first { $0.id == id }
        }, makeID: { liftID })
        await queue.submitVideoBackedPRs(for: workout, videoURLsBySetID: [setID: source], existingLifts: [], selectedSetIDs: [setID])
        XCTAssertEqual(queue.pendingSubmissions.first?.state, .failed)
        XCTAssertEqual(queue.pendingSubmissions.first?.submissionID, liftID)
        let attached = await wire.attachedAssetID
        let assetID = try XCTUnwrap(attached.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(try media.stagedLiftVideo(ownerID: ownerID, liftID: liftID)?.attemptedAssetID, assetID)
        await wire.setFinalizationRepliesAvailable(true)
        lifts.shareable = false
        lifts.saved?.videoAssetID = UUID()
        let requestsBeforeRetries = await wire.requestCount
        await queue.retryFailedSubmissions()
        XCTAssertEqual(queue.pendingSubmissions.first?.state, .failed)
        XCTAssertTrue(lifts.receiptAssetChecks.isEmpty)
        let requestsAfterMismatch = await wire.requestCount
        XCTAssertEqual(requestsAfterMismatch, requestsBeforeRetries)

        lifts.saved?.videoAssetID = assetID
        try FileManager.default.removeItem(at: source)
        await queue.retryFailedSubmissions()
        XCTAssertEqual(queue.pendingSubmissions.first?.state, .submitted)
        XCTAssertEqual(lifts.receiptAssetChecks, [assetID])
        XCTAssertEqual(lifts.insertions, [liftID])
        XCTAssertEqual(syncCalls, 1)
        let storageRequests = await wire.storageRequestCount
        XCTAssertEqual(storageRequests, 1)
        let requestsAfterReceipt = await wire.requestCount
        XCTAssertEqual(requestsAfterReceipt, requestsBeforeRetries + 1)
    }

    private func proofWorkout() -> CompletedWorkout {
        let date = Date()
        let workoutID = UUID()
        let movement = WorkoutExerciseSnapshot(
            id: UUID(), sourcePrescriptionID: nil, exerciseID: "barbell_bench_press",
            exerciseName: "Barbell Bench Press", bodyPart: "Chest", equipment: "Barbell",
            targetSets: 1, targetReps: "1", restSeconds: 120, order: 0, notes: "", rankingExerciseID: "bench"
        )
        let set = WorkoutSetLog(
            id: UUID(), prescriptionID: movement.id, performedAt: date, setNumber: 1, weight: 315,
            reps: 1, rpe: 8, isWarmup: false, isComplete: true, workoutID: workoutID
        )
        return CompletedWorkout(
            id: workoutID, source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Proof recovery", dayLabel: "Today", startedAt: date.addingTimeInterval(-1_800),
            completedAt: date, duration: 1_800, effort: 3, notes: "", gymID: nil, bodyweight: 195,
            unit: .pounds, exercises: [movement], sets: [set], linkedSubmissionIDs: []
        )
    }

    @MainActor
    private func verifyRecovery(remoteObjectExists: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let ownerID = UUID()
        let liftID = UUID()
        let client = try recoveryClient(ownerID: ownerID)
        let original = try await copyFixtureVideo(to: root)
        let originalBytes = try Data(contentsOf: original)
        let wire = RecoveryWire(ownerID: ownerID, liftID: liftID, data: originalBytes, objectExists: remoteObjectExists)
        func makeService() -> SupabaseMediaUploadService {
            SupabaseMediaUploadService(
                client: client,
                fetch: { try await wire.finalize($0) },
                storageSession: StorageHTTPSession(
                    fetch: { try await wire.storage($0) },
                    upload: { _, _ in throw LiftRankServiceError.configurationMissing }
                ),
                recoveryRoot: root
            )
        }
        do {
            _ = try await makeService().uploadLiftVideo(localURL: original, liftID: liftID, ownerID: ownerID) { _ in }
            XCTFail("The first upload must lose its acknowledgement.")
        } catch is LiftRankServiceError {
            let initialRequests = await wire.requestCount
            XCTAssertEqual(initialRequests, 1)
        }
        let reopenedService = makeService()
        XCTAssertEqual(reopenedService.pendingLiftVideos(ownerID: ownerID).map(\.id), [liftID])
        XCTAssertTrue(reopenedService.pendingLiftVideos(ownerID: UUID()).isEmpty)

        let mismatch = root.appendingPathComponent("mismatch.mp4")
        var differentBytes = originalBytes
        differentBytes[0] ^= 1
        try differentBytes.write(to: mismatch)
        do {
            _ = try await reopenedService.resumeLiftVideo(
                localURL: mismatch, liftID: liftID, ownerID: ownerID, currentAssetID: nil
            ) { _ in }
            XCTFail("A different file must never resume this attempt.")
        } catch let error as LiftVideoAttachmentError {
            XCTAssertEqual(error, .originalVideoRequired)
        }
        let requestsAfterMismatch = await wire.requestCount
        XCTAssertEqual(requestsAfterMismatch, 1)

        try FileManager.default.removeItem(at: original)
        let asset = try await reopenedService.resumeLiftVideo(
            localURL: nil, liftID: liftID, ownerID: ownerID, currentAssetID: nil
        ) { _ in }
        let postedPaths = await wire.postedPaths
        XCTAssertEqual(postedPaths.count, remoteObjectExists ? 1 : 2)
        XCTAssertEqual(Set(postedPaths).count, 1)
        XCTAssertTrue(postedPaths.first?.hasSuffix("/lift-videos/\(asset.storagePath)") == true)
        XCTAssertTrue(reopenedService.pendingLiftVideos(ownerID: ownerID).isEmpty)

        let reconfirmed = try await makeService().resumeLiftVideo(
            localURL: nil, liftID: liftID, ownerID: ownerID, currentAssetID: asset.id
        ) { _ in }
        XCTAssertEqual(reconfirmed.id, asset.id)
        let verifiedPaths = await wire.postedPaths
        XCTAssertEqual(verifiedPaths, postedPaths)
    }

    @MainActor
    private func recoveryClient(ownerID: UUID) throws -> SupabaseClient {
        let auth = InMemorySupabaseAuthStorage()
        let storageKey = "proof-recovery-test"
        let session = Session(
            accessToken: "offline-recovery-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        try auth.store(key: storageKey, value: JSONEncoder().encode(session))
        return SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://proof-recovery.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: auth, storageKey: storageKey, autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
    }

    @MainActor
    private func copyFixtureVideo(to root: URL) async throws -> URL {
        let forum = MockForumService(repository: DemoRepository())
        let posts = try await forum.posts(communityID: nil, limit: 20, offset: 0)
        let fixture = try XCTUnwrap(posts.first { $0.title == "Video test · App recording" }?.attachments.first)
        let original = root.appendingPathComponent("original.mp4")
        try await FileManager.default.copyItem(at: forum.mediaURL(for: fixture), to: original)
        return original
    }
}

@MainActor
private final class RecoveryLiftService: LiftService {
    var shareable = true
    private(set) var insertions: [UUID] = []
    private(set) var manualInsertions: [UUID] = []
    private(set) var bindingChecks: [UUID] = []
    private(set) var receiptAssetChecks: [UUID] = []
    private var workoutPRSource: WorkoutPRCandidate?
    var saved: LiftSubmission?
    var afterInsert: ((LiftSubmission) throws -> Void)?

    func submissions() async throws -> [LiftSubmission] { saved.map { [$0] } ?? [] }
    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission {
        manualInsertions.append(submission.id)
        return try insert(submission)
    }
    func publishWorkoutPR(
        _ candidate: WorkoutPRCandidate, submissionID: UUID, ownerID: UUID, submission: LiftSubmission?,
        expectedCurrentAssetID: UUID?
    ) async throws -> LiftSubmission {
        if let expectedCurrentAssetID {
            receiptAssetChecks.append(expectedCurrentAssetID)
            guard submission == nil, let saved, saved.id == submissionID, saved.userID == ownerID,
                  workoutPRSource == candidate, saved.videoAssetID == expectedCurrentAssetID
            else { throw LiftRankServiceError.permissionDenied }
            return saved
        }
        if submission == nil { bindingChecks.append(submissionID) }
        guard shareable else { throw LiftRankServiceError.permissionDenied }
        if let saved, saved.id == submissionID, saved.userID == ownerID {
            guard workoutPRSource == candidate else { throw LiftRankServiceError.permissionDenied }
            return saved
        }
        guard let submission, submission.id == submissionID, submission.userID == ownerID else {
            throw LiftRankServiceError.permissionDenied
        }
        workoutPRSource = candidate
        return try insert(submission)
    }
    private func insert(_ submission: LiftSubmission) throws -> LiftSubmission {
        insertions.append(submission.id)
        saved = submission
        try afterInsert?(submission)
        return submission
    }
    func removeSubmission(id: UUID) async throws { saved = nil }
    func vote(liftID: UUID, vote: LiftVoteValue?) async throws {}
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws {}
}

@MainActor
private final class RecoveryWorkoutPersistence: WorkoutPersistenceStore {
    var loadError: String? { nil }
    var snapshot: WorkoutPersistenceSnapshot?
    var shouldFail = false
    func loadSnapshot() -> WorkoutPersistenceSnapshot? { snapshot }
    func saveSnapshot(_ snapshot: WorkoutPersistenceSnapshot) throws {
        if shouldFail { throw CocoaError(.fileWriteOutOfSpace) }
        self.snapshot = snapshot
    }
    func legacyWorkoutRecords() -> [LegacyWorkoutRecordValue] { [] }
    func reset() { snapshot = nil }
}

private actor RecoveryWire {
    let ownerID: UUID
    let liftID: UUID
    let data: Data
    let objectExists: Bool
    let loseFirstUpload: Bool
    private(set) var requestCount = 0
    private(set) var storageRequestCount = 0
    private(set) var postedPaths: [String] = []
    private(set) var attachedAssetID: String?
    private var finalizationRepliesAvailable = true

    init(ownerID: UUID, liftID: UUID, data: Data, objectExists: Bool, loseFirstUpload: Bool = true) {
        self.ownerID = ownerID
        self.liftID = liftID
        self.data = data
        self.objectExists = objectExists
        self.loseFirstUpload = loseFirstUpload
    }

    func storage(_ request: URLRequest) throws -> (Data, URLResponse) {
        requestCount += 1
        storageRequestCount += 1
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-recovery-owner")
        if request.httpMethod == "POST" {
            postedPaths.append(url.path)
            if loseFirstUpload && postedPaths.count == 1 { throw URLError(.timedOut) }
            return try response(url, body: ["Id": "mock-object", "Key": url.path])
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(url.path, postedPaths.first)
        if objectExists {
            return (data, try http(url, status: 200))
        }
        return try response(url, status: 404, body: ["statusCode": "404", "message": "Object not found"])
    }

    func setFinalizationRepliesAvailable(_ available: Bool) { finalizationRepliesAvailable = available }

    func finalize(_ request: URLRequest) throws -> (Data, URLResponse) {
        requestCount += 1
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-recovery-owner")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.lastPathComponent, "complete_lift_media_upload_if_current")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual((body["target_lift_id"] as? String).flatMap(UUID.init(uuidString:)), liftID)
        let assetID = try XCTUnwrap(body["target_asset_id"] as? String)
        let path = try XCTUnwrap(body["uploaded_storage_path"] as? String)
        XCTAssertTrue(postedPaths.first?.hasSuffix("/lift-videos/\(path)") == true)
        if let attachedAssetID {
            if finalizationRepliesAvailable {
                XCTAssertEqual(body["expected_asset_id"] as? String, attachedAssetID)
            }
            XCTAssertEqual(assetID, attachedAssetID)
        } else {
            XCTAssertTrue(body["expected_asset_id"] is NSNull)
        }
        attachedAssetID = assetID
        if !finalizationRepliesAvailable { throw URLError(.timedOut) }
        return try response(url, body: [
            "id": assetID, "owner_id": ownerID.uuidString, "storage_path": path,
            "content_type": "video/mp4", "byte_count": data.count, "created_at": "2026-12-01T12:00:00Z"
        ])
    }

    private func response(_ url: URL, status: Int = 200, body: [String: Any]) throws -> (Data, URLResponse) {
        (try JSONSerialization.data(withJSONObject: body), try http(url, status: status))
    }

    private func http(_ url: URL, status: Int) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }
}
