import XCTest
import Supabase
@testable import LiftRank

final class CompeteTests: XCTestCase {
    private let viewer = UUID()
    private let first = UUID()
    private let second = UUID()

    func testNearbyPreservesServerRanksAndFiltersBeforeSelectingNeighbors() {
        let blocked = standing(id: UUID(), rank: 16, pounds: 1_266)
        let excluded = standing(id: UUID(), rank: 17, pounds: 1_260)
        let above = standing(id: first, rank: 15, pounds: 1_262)
        let own = standing(id: viewer, rank: 18, pounds: 1_255)
        let below = standing(id: second, rank: 19, pounds: 1_249)

        let rows = CompeteStanding.nearby(in: [below, own, blocked, excluded, above], viewerID: viewer,
                                         excluding: [blocked.id, excluded.id])

        XCTAssertEqual(rows.map(\.rank), [15, 18, 19])
        XCTAssertEqual(above.gapText(from: own, unit: .pounds), "7 lb ahead")
        XCTAssertEqual(below.gapText(from: own, unit: .pounds), "6 lb behind")
        XCTAssertEqual(above.gapText(from: own, unit: .kilograms), "3.2 kg ahead")
        let immediate = standing(id: first, rank: 17, pounds: 1_262)
        let adjacent = CompeteStanding.nearby(in: [immediate, own, below], viewerID: viewer, excluding: [])
        XCTAssertEqual(adjacent.map(\.rank), [17, 18, 19])
    }

    func testNearbyShowsTiesEdgesAndUnrankedCleanly() {
        let own = standing(id: viewer, rank: 1, pounds: 1_255)
        let tied = standing(id: first, rank: 1, pounds: 1_255)
        let last = standing(id: second, rank: 8, pounds: 1_245)

        XCTAssertEqual(CompeteStanding.nearby(in: [own, tied, last], viewerID: viewer, excluding: []).map(\.id), [viewer, first])
        XCTAssertEqual(CompeteStanding.nearby(in: [own, tied, last], viewerID: second, excluding: []).map(\.id), [first, second])
        XCTAssertTrue(CompeteStanding.nearby(in: [tied, last], viewerID: viewer, excluding: []).isEmpty)
        XCTAssertEqual(tied.gapText(from: own, unit: .pounds), "Tied with you")
    }

    func testChoicesOmitSelfBlockedAndExcludedAndDeduplicate() {
        let excluded = UUID()
        let blocked = UUID()
        let ids = [first, viewer, blocked, first, excluded, second]
        let candidates = ids.map { CompeteAthlete(id: $0, name: "Athlete") }

        XCTAssertEqual(CompeteAthlete.choices(candidates, excluding: [viewer, blocked, excluded]).map(\.id), [first, second])
    }

    func testLinksPreserveExplicitNonViewerPairAndMode() throws {
        let pair = try XCTUnwrap(URL(string: "https://liftrivals.com/friends/?first=\(first)&compare=\(second)&view=rival"))
        let result = try XCTUnwrap(CompeteRoute(url: pair))
        XCTAssertEqual(result.firstID, first)
        XCTAssertEqual(result.secondID, second)
        XCTAssertEqual(result.screen, .allExercises)

        let direct = try XCTUnwrap(URL(string: "liftrank://friends?compare=\(first)&view=sets"))
        XCTAssertEqual(CompeteRoute(url: direct)?.screen, .headToHead)
        XCTAssertNil(CompeteRoute(url: try XCTUnwrap(URL(string: "liftrank://friends?first=\(first)&compare=\(first)"))))
        XCTAssertNil(CompeteRoute(url: try XCTUnwrap(URL(string: "liftrank://friends?compare=\(first)&compare=\(second)"))))
        XCTAssertNil(CompeteRoute(url: try XCTUnwrap(URL(string: "https://example.com/friends/?compare=choose"))))

        let chooser = try XCTUnwrap(URL(string: "https://liftrivals.com/friends/?compare=choose&exclude=\(second)"))
        XCTAssertEqual(CompeteRoute(url: chooser)?.excludedID, second)
        XCTAssertNil(CompeteRoute(url: chooser)?.secondID)

        let saved = try XCTUnwrap(URL(string: "https://liftrivals.com/friends/?compare=\(first)&saved=1"))
        XCTAssertEqual(CompeteRoute(url: saved)?.secondID, first)
        XCTAssertEqual(CompeteRoute(url: saved)?.resolvesSavedBookmark, true)
    }

    func testAllExercisesGivesWinsOnlyToSharedSetups() throws {
        let early = Date(timeIntervalSince1970: 100)
        let late = Date(timeIntervalSince1970: 200)
        let oldFirst = record(for: first, kilograms: 100, at: early, setup: "w1")
        let oldSecond = record(for: second, kilograms: 110, at: early, setup: "w1")
        let newFirst = record(for: first, kilograms: 75, at: late, setup: "w2")
        let newSecond = record(for: second, kilograms: 70, at: late, setup: "w2")
        let displayOnly = record(for: second, kilograms: 140, at: late, setup: nil)

        let rows = RivalComparisonExercise.rows(
            records: [oldFirst, oldSecond, newFirst, newSecond, displayOnly],
            firstID: first, secondID: second, catalog: [], estimated: false
        )
        let bench = try XCTUnwrap(rows.first)
        XCTAssertEqual(bench.first?.id, newFirst.id)
        XCTAssertEqual(bench.second?.id, newSecond.id)
        XCTAssertTrue(bench.compatible)
        XCTAssertEqual(bench.winner, 0)

        let unmatched = RivalComparisonExercise.rows(
            records: [newFirst, displayOnly], firstID: first, secondID: second, catalog: [], estimated: false
        )
        XCTAssertFalse(try XCTUnwrap(unmatched.first).compatible)
        XCTAssertNil(unmatched.first?.winner)
        XCTAssertFalse(displayOnly.isValid(for: [viewer, first], viewerID: viewer))
    }

    func testSavedComparisonDateRangeUsesTheWebsiteUTCDateBoundary() throws {
        let settings = SavedComparisonSettings(start: "2026-12-12", through: "2026-12-12", unit: "kg",
                                               metric: "estimated", group: "sbd", supporting: "shared", viewerSlot: "right")
        XCTAssertTrue(settings.isValid)
        let formatter = ISO8601DateFormatter()
        XCTAssertFalse(settings.includes(try XCTUnwrap(formatter.date(from: "2026-12-11T23:59:59Z"))))
        XCTAssertTrue(settings.includes(try XCTUnwrap(formatter.date(from: "2026-12-12T00:00:00Z"))))
        XCTAssertTrue(settings.includes(try XCTUnwrap(formatter.date(from: "2026-12-12T23:59:59Z"))))
        XCTAssertFalse(settings.includes(try XCTUnwrap(formatter.date(from: "2026-12-13T00:00:00Z"))))
        var invalid = settings
        invalid.start = "2026-02-30"
        XCTAssertFalse(invalid.isValid)
    }

    @MainActor
    func testMatchupScoresOnlySelectedSetupsInEitherOrder() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let template = try XCTUnwrap(repository.lifts.first)
        func match(_ movement: CompetitiveMovement, _ own: Double, _ other: Double, reps: Int = 1) -> RivalLiftComparison {
            var a = template
            a.id = UUID()
            a.userID = viewer
            a.exerciseID = movement.canonicalExerciseID
            a.competitiveMovement = movement
            a.normalizedWeightKilograms = RankingCalculator.poundsToKilograms(own)
            a.repetitions = reps
            var b = a
            b.id = UUID()
            b.userID = first
            b.normalizedWeightKilograms = RankingCalculator.poundsToKilograms(other)
            b.repetitions = 1
            return .init(ownLift: a, rivalLift: b)
        }
        let rows = [match(.backSquat, 405, 365), match(.barbellBenchPress, 205, 315),
                    match(.conventionalDeadlift, 455, 495), match(.dumbbellBenchPress, 75, 75, reps: 8)]
        let big = rows.filter { LiftComparisonGroup.sbd.matches($0.ownLift, bodyPart: nil) }
        let score = LiftMatchup(big, estimated: false, viewerIsFirst: true)
        XCTAssertEqual(score.firstWins, 1)
        XCTAssertEqual(score.secondWins, 2)
        XCTAssertEqual(score.ties, 0)
        XCTAssertEqual(score.firstShare, 1065.0 / 2240, accuracy: 0.000001)
        XCTAssertEqual(score.difference, RankingCalculator.poundsToKilograms(-110), accuracy: 0.000001)
        let reversed = LiftMatchup(rows, estimated: false, viewerIsFirst: false)
        XCTAssertEqual(reversed.firstWins, 2)
        XCTAssertEqual(reversed.ties, 1)
        XCTAssertEqual(reversed.difference, -score.difference, accuracy: 0.000001)
        let estimated = LiftMatchup(rows, estimated: true, viewerIsFirst: false)
        XCTAssertEqual(estimated.secondWins, 2)
        XCTAssertEqual(estimated.ties, 0)
        XCTAssertEqual(LiftMatchup([], estimated: true, viewerIsFirst: false).firstShare, 0)
        XCTAssertEqual(rows.filter { LiftComparisonGroup.upperPush.matches($0.ownLift, bodyPart: nil) }.count, 2)
        XCTAssertTrue(LiftComparisonGroup.arms.matches(template, bodyPart: "Triceps"))
        XCTAssertFalse(SavedComparisonSettings(unit: "kg", metric: "recorded", group: "upperPush",
                                               supporting: "all", viewerSlot: "right").isValid)
    }

    @MainActor
    func testSeededPairFiltersBeforeChoosingBestSetsAndCanClearDates() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let service = MockLiftService(repository: repository)
        var lift = try XCTUnwrap(repository.lifts.first)
        lift.userID = first
        lift.performedAt = Date(timeIntervalSince1970: 86_399)
        var next = lift
        next.id = UUID()
        next.performedAt = Date(timeIntervalSince1970: 86_400)
        repository.lifts = [lift, next]
        func load(_ day: String?) async throws -> [UUID] {
            let range = SavedComparisonSettings(start: day, through: day, unit: "lb", metric: "recorded",
                                                group: "sbd", supporting: "all", viewerSlot: "right")
            return try await service.headToHeadComparison(targetID: first, viewerID: repository.currentProfile.id,
                                                          viewerIsFirst: false, settings: range).lifts.map(\.id)
        }
        let empty = try await load("1970-01-03")
        let bounded = try await load("1970-01-01")
        let cleared = try await load(nil)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(bounded, [lift.id])
        XCTAssertEqual(cleared, [lift.id, next.id])
    }

    private func standing(id: UUID, rank: Int, pounds: Double) -> CompeteStanding {
        .init(id: id, name: "Athlete", rank: rank, totalKilograms: RankingCalculator.poundsToKilograms(pounds))
    }

    private func record(for athlete: UUID, kilograms: Double, at date: Date, setup: String?) -> RivalComparisonRecord {
        .init(id: UUID(), userID: athlete, exerciseID: "barbell-bench-press", exerciseName: "Bench press", kind: .weightReps,
              kilograms: kilograms, reps: 5, equipment: .raw, variation: "Workout equipment: barbell",
              perHand: false, performedAt: date, source: "Shared workout set", publishedProfile: false, comparisonSetup: setup)
    }
}

@MainActor
final class WorkoutSharingServiceTests: XCTestCase {
    private let ownerID = UUID()
    private let workoutID = UUID()
    private let shareID = UUID(uuidString: "ABCDEF12-3456-4789-ABCD-ABCDEF123456")!

    func testMissingRecordHasKnownPrivateBaselineButMalformedAndDuplicateRowsFail() async throws {
        let valid = shareRow()
        var missingRemoval = valid
        missingRemoval["removed_at"] = nil
        let otherWorkoutID = UUID()
        let (service, _) = try makeService([
            reply([valid]),
            reply([valid, valid]),
            reply([missingRemoval]),
            reply([shareRow(ownerID: UUID())]),
        ])
        let requested = [workoutID, otherWorkoutID, workoutID]
        let saved = try await service.ownWorkoutShares(workoutIDs: requested, ownerID: ownerID)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved[workoutID]?.audience, .public)
        XCTAssertEqual(saved[otherWorkoutID]?.audience, .private)
        XCTAssertNil(saved[otherWorkoutID]?.record)

        for _ in 0..<3 {
            do {
                _ = try await service.ownWorkoutShares(workoutIDs: requested, ownerID: ownerID)
                XCTFail("An invalid owner response cannot establish a sharing baseline")
            } catch let error as WorkoutSharingError {
                XCTAssertEqual(error, .invalidResponse)
            }
        }
    }

    func testLostAcknowledgementConfirmsOnceWithoutRepeatingWrite() async throws {
        var prior = shareRow()
        prior["removed_at"] = "2026-12-24T21:09:04.123456+00:00"
        var saved = shareRow()
        saved["audience"] = "friends"
        saved["title"] = "Updated workout"
        let (service, transport) = try makeService([
            reply([prior]), reply(["message": "lost acknowledgement"], status: 503), reply([saved])
        ])
        let states = try await service.ownWorkoutShares(workoutIDs: [workoutID], ownerID: ownerID)
        let baseline = try XCTUnwrap(states[workoutID])
        XCTAssertEqual(baseline.audience, .private)
        let result = try await service.setWorkoutSharing(
            audience: .friends, title: "  Updated workout  ", detail: "", baseline: baseline, ownerID: ownerID
        )
        XCTAssertEqual(result.audience, .friends)
        let requests = await transport.requests
        XCTAssertEqual(requests.compactMap { $0.url?.lastPathComponent },
                       ["get_own_workout_share_states", "set_own_workout_share", "get_own_workout_share_states"])
        let body = try jsonBody(requests[1])
        let expected = try XCTUnwrap(body["expected"] as? [String: Any])
        XCTAssertEqual(Set(expected.keys), ["id", "title", "detail", "audience", "removed_at"])
        XCTAssertEqual(expected["id"] as? String, "abcdef12-3456-4789-abcd-abcdef123456")
        XCTAssertEqual(expected["removed_at"] as? String, prior["removed_at"] as? String)
        XCTAssertEqual(body["share_title"] as? String, "Updated workout")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer offline-sharing-owner")
    }

    func testConcurrentChangeRequiresReloadAndSendsExplicitNullRemovedAt() async throws {
        var newer = shareRow()
        newer["audience"] = "gym"
        let (service, transport) = try makeService([
            reply([shareRow()]), reply(["code": "40001", "message": "saved sharing changed"], status: 409), reply([newer])
        ])
        let states = try await service.ownWorkoutShares(workoutIDs: [workoutID], ownerID: ownerID)
        let baseline = try XCTUnwrap(states[workoutID])
        do {
            _ = try await service.setWorkoutSharing(audience: .friends, title: "Shared workout", detail: "",
                                                    baseline: baseline, ownerID: ownerID)
            XCTFail("A compare-and-set conflict requires a fresh baseline")
        } catch let error as WorkoutSharingError {
            XCTAssertEqual(error, .conflict)
        }
        let requests = await transport.requests
        let body = try jsonBody(requests[1])
        let expected = try XCTUnwrap(body["expected"] as? [String: Any])
        XCTAssertTrue(expected["removed_at"] is NSNull)
        XCTAssertEqual(requests.filter { $0.url?.lastPathComponent == "set_own_workout_share" }.count, 1)
    }

    func testViewerUsesAllowlistedPayloadAndAnonymousPreview() async throws {
        let timestamp = "2026-12-24T21:09:04.123456+00:00"
        let exerciseID = UUID().uuidString
        let targetID = UUID()
        let payload: [String: Any] = [
            "id": workoutID.uuidString, "unit": "kilograms", "duration": 1200,
            "notes": "private workout notes", "sourcePlanID": UUID().uuidString,
            "exercises": [["id": exerciseID, "exerciseID": "barbell_bench_press",
                           "exerciseName": "Bench press", "notes": "private exercise notes"]],
            "sets": [["id": UUID().uuidString, "prescriptionID": exerciseID, "setNumber": 1, "weight": 60,
                      "reps": 5, "rpe": NSNull(), "isWarmup": false, "isComplete": true, "recordedUnit": "kilograms"]],
        ]
        let row: [String: Any] = [
            "share_id": shareID.uuidString, "workout_id": workoutID.uuidString, "owner_id": targetID.uuidString,
            "audience": "public", "title": "Shared session", "detail": "Visible description",
            "completed_at": timestamp, "payload": payload,
        ]
        var otherOwner = row
        otherOwner["owner_id"] = UUID().uuidString
        let (service, transport) = try makeService([reply([row]), reply([] as [[String: Any]]), reply([otherOwner])])
        let page = try await service.profileSharedWorkouts(
            ownerID: targetID, viewerID: ownerID, before: nil, limit: 1, workoutID: nil, publicPreview: true
        )
        let workout = try XCTUnwrap(page.workouts.first)
        XCTAssertEqual(workout.title, "Shared session")
        XCTAssertEqual(workout.exercises.first?.exerciseName, "Bench press")
        XCTAssertEqual(workout.sets.first?.weight, 60)
        XCTAssertFalse(Mirror(reflecting: workout).children.contains { $0.label == "notes" || $0.label == "sourcePlanID" })
        let cursor = try XCTUnwrap(page.nextCursor)
        XCTAssertEqual(cursor.completedAt, timestamp)
        _ = try await service.profileSharedWorkouts(
            ownerID: targetID, viewerID: ownerID, before: cursor, limit: 1, workoutID: nil, publicPreview: true
        )
        do {
            _ = try await service.profileSharedWorkouts(
                ownerID: targetID, viewerID: ownerID, before: nil, limit: 1, workoutID: workoutID, publicPreview: false
            )
            XCTFail("Shared workout detail must match its requested owner")
        } catch let error as WorkoutSharingError {
            XCTAssertEqual(error, .invalidResponse)
        }
        let requests = await transport.requests
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer offline-public-key")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer offline-sharing-owner")
        let secondBody = try jsonBody(requests[1])
        XCTAssertEqual(secondBody["before_completed_at"] as? String, timestamp)
        XCTAssertEqual((secondBody["before_workout_id"] as? String).flatMap(UUID.init(uuidString:)), workoutID)
    }

    func testCompletedLiftPrivacyChecksExpectedValueAndConfirmsWithoutSecondWrite() async throws {
        let setID = UUID()
        let publicLift = completedLiftRow(setID: setID, isPrivate: false)
        let privateLift = completedLiftRow(setID: setID, isPrivate: true)
        let (service, transport) = try makeService([
            reply(["public_by_default": true, "records": [publicLift]]),
            reply(["message": "lost acknowledgement"], status: 503),
            reply(["public_by_default": true, "records": [privateLift]]),
            reply(["public_by_default": true, "records": [privateLift]]),
        ])
        let page = try await service.profileCompletedLifts(ownerID: ownerID, viewerID: ownerID, before: nil,
                                                           publicPreview: false)
        let baseline = try XCTUnwrap(page.records.first)
        XCTAssertTrue(baseline.canEditPrivacy)
        let saved = try await service.setCompletedLiftPrivacy(true, baseline: baseline, ownerID: ownerID)
        XCTAssertTrue(saved)
        do {
            _ = try await service.profileCompletedLifts(ownerID: ownerID, viewerID: ownerID, before: nil,
                                                        publicPreview: true)
            XCTFail("Public preview must reject private sets even for the owner")
        } catch let error as WorkoutSharingError {
            XCTAssertEqual(error, .invalidResponse)
        }
        let requests = await transport.requests
        XCTAssertEqual(requests.compactMap { $0.url?.lastPathComponent },
                       ["get_profile_completed_lifts", "set_own_completed_lift_privacy",
                        "get_profile_completed_lifts", "get_profile_completed_lifts"])
        let body = try jsonBody(requests[1])
        XCTAssertEqual((body["target_set_id"] as? String).flatMap(UUID.init(uuidString:)), setID)
        XCTAssertEqual(body["expected_private"] as? Bool, false)
        XCTAssertEqual(body["new_private"] as? Bool, true)
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer offline-public-key")
    }

    func testPublishCompletedLiftsWritesOnlyOneConfirmedSetting() async throws {
        let (service, transport) = try makeService([
            reply(["public_by_default": false, "records": [] as [[String: Any]]]),
            reply(NSNull()),
            reply(["public_by_default": true, "records": [] as [[String: Any]]]),
        ])
        let baseline = try await service.profileCompletedLifts(ownerID: ownerID, viewerID: ownerID, before: nil,
                                                               publicPreview: false)
        let enabled = try await service.setPublishCompletedLifts(true, baseline: baseline, ownerID: ownerID)
        XCTAssertTrue(enabled)
        let requests = await transport.requests
        XCTAssertEqual(requests.compactMap { $0.url?.lastPathComponent },
                       ["get_profile_completed_lifts", "save_own_settings", "get_profile_completed_lifts"])
        let body = try jsonBody(requests[1])
        XCTAssertEqual(body["changes"] as? [String: String], ["publish_completed_lifts": "true"])
        XCTAssertEqual(body["expected"] as? [String: String], ["publish_completed_lifts": "false"])
    }

    private func shareRow(ownerID: UUID? = nil) -> [String: Any] {
        ["id": shareID.uuidString, "owner_id": (ownerID ?? self.ownerID).uuidString, "workout_id": workoutID.uuidString,
         "audience": "public", "title": "Shared workout", "detail": "", "removed_at": NSNull()]
    }

    private func completedLiftRow(setID: UUID, isPrivate: Bool) -> [String: Any] {
        ["workout_id": workoutID.uuidString, "set_id": setID.uuidString, "completed_at": "2026-12-24T21:09:04Z",
         "exercise_name": "Bench press", "tracking_type": "Weight + Reps", "set_number": 1, "weight_kg": 60,
         "reps": 5, "seconds": NSNull(), "is_warmup": false, "is_private": isPrivate]
    }

    private func reply(_ json: Any, status: Int = 200) throws -> WorkoutSharingTestTransport.Reply {
        try .init(status: status, data: JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed]))
    }

    private func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        let bytes = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private func makeService(
        _ replies: [WorkoutSharingTestTransport.Reply]
    ) throws -> (SupabaseWorkoutSyncService, WorkoutSharingTestTransport) {
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "offline-workout-sharing-test"
        let session = Session(
            accessToken: "offline-sharing-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-sharing-refresh",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        try storage.store(key: storageKey, value: JSONEncoder().encode(session))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://workout-sharing.example.test")),
            supabaseKey: "offline-public-key",
            options: .init(auth: .init(storage: storage, storageKey: storageKey,
                                       autoRefreshToken: false, emitLocalSessionAsInitialSession: true))
        )
        let transport = WorkoutSharingTestTransport(replies: replies)
        return (SupabaseWorkoutSyncService(client: client) { request in try await transport.fetch(request) }, transport)
    }
}

private actor WorkoutSharingTestTransport {
    struct Reply: Sendable {
        let status: Int
        let data: Data
    }

    private let replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(replies: [Reply]) { self.replies = replies }

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        let index = requests.count
        requests.append(request)
        guard replies.indices.contains(index), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: replies[index].status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            throw URLError(.badServerResponse)
        }
        return (replies[index].data, response)
    }
}
