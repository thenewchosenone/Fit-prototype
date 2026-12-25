import XCTest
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
