import Combine
import Observation
import Supabase
import SwiftUI
import UIKit
import XCTest
@testable import LiftRank

private final class TestWorkoutRestNotificationScheduler: WorkoutRestNotificationScheduling {
    private(set) var scheduled: [(endsAt: Date, exerciseName: String)] = []
    private(set) var cancelCount = 0

    func schedule(endsAt: Date, exerciseName: String) {
        scheduled.append((endsAt, exerciseName))
    }

    func cancel() {
        cancelCount += 1
    }
}

final class AccentSelectionTests: XCTestCase {
    func testAccentSelectionUpdatesTokensAndPersists() {
        let selection = LiftAccentSelection.shared
        let original = selection.value
        defer { selection.value = original }

        XCTAssertEqual(LiftTheme.classic.defaultAccent, .lime)
        XCTAssertEqual(Set(LiftAccent.allCases.map(\.rawValue)).count, 12)
        selection.value = .lime
        let lime = UIColor(Color.liftLime)
        let updated = expectation(description: "Accent token observation changes")
        withObservationTracking {
            _ = Color.liftLime
        } onChange: {
            updated.fulfill()
        }

        selection.value = .blue
        wait(for: [updated], timeout: 1)
        XCTAssertNotEqual(lime, UIColor(Color.liftLime))
        XCTAssertEqual(UserDefaults.standard.string(forKey: "liftrank.accent"), LiftAccent.blue.rawValue)
    }

    func testAccentPaletteContrastForTextAndControls() {
        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
            func linear(_ channel: CGFloat) -> Double {
                let value = Double(channel)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        func contrast(_ first: UIColor, _ second: UIColor) -> Double {
            let values = [luminance(first), luminance(second)].sorted()
            return (values[1] + 0.05) / (values[0] + 0.05)
        }
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        for accent in LiftAccent.allCases {
            let text = UIColor(accent.text)
            let fill = UIColor(accent.fill)
            XCTAssertGreaterThanOrEqual(contrast(text.resolvedColor(with: light), UIColor(Color.liftCard).resolvedColor(with: light)), 4.5, accent.rawValue)
            XCTAssertGreaterThanOrEqual(contrast(text.resolvedColor(with: light), UIColor(Color.liftCardRaised).resolvedColor(with: light)), 4.5, accent.rawValue)
            XCTAssertGreaterThanOrEqual(contrast(text.resolvedColor(with: dark), UIColor(Color.liftBackground).resolvedColor(with: dark)), 4.5, accent.rawValue)
            XCTAssertGreaterThanOrEqual(contrast(fill, UIColor(Color.liftOnAccent)), 4.5, accent.rawValue)
        }
    }
}

private final class TestWorkoutVideoStore: WorkoutVideoStoring {
    let url: URL
    private(set) var savedData: Data?
    private(set) var savedExtension: String?
    private(set) var savedSourceURL: URL?
    private(set) var removedURLs: [URL] = []

    init(url: URL) {
        self.url = url
    }

    func save(_ data: Data, fileExtension: String) async throws -> URL {
        savedData = data
        savedExtension = fileExtension
        return url
    }

    func save(from sourceURL: URL, fileExtension: String) async throws -> URL {
        savedSourceURL = sourceURL
        savedExtension = fileExtension
        return url
    }

    func remove(_ url: URL) { removedURLs.append(url) }
    func prune(retaining URLs: Set<URL>, olderThan cutoff: Date) {}
}

@MainActor
private final class GatedWorkoutPRLiftSubmitter: WorkoutPRLiftSubmitting {
    private(set) var attemptCount = 0
    private var release: CheckedContinuation<LiftSubmission?, Never>?

    func resumeWorkoutPRVideo(submissionID: UUID, candidate: WorkoutPRCandidate, videoURL: URL?) async throws {
        throw LiftRankServiceError.configurationMissing
    }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?
    ) async -> LiftSubmission? {
        attemptCount += 1
        return await withCheckedContinuation { continuation in
            release = continuation
        }
    }

    func releaseSubmission(_ submission: LiftSubmission? = nil) {
        release?.resume(returning: submission)
        release = nil
    }
}

@MainActor
private final class FlakyWorkoutPRLiftSubmitter: WorkoutPRLiftSubmitting {
    private let delegate: any WorkoutPRLiftSubmitting
    private(set) var attemptCount = 0
    private(set) var submissionIDs: [UUID] = []
    var remainingFailures: Int

    init(delegate: any WorkoutPRLiftSubmitting, remainingFailures: Int) {
        self.delegate = delegate
        self.remainingFailures = remainingFailures
    }

    func resumeWorkoutPRVideo(submissionID: UUID, candidate: WorkoutPRCandidate, videoURL: URL?) async throws {
        try await delegate.resumeWorkoutPRVideo(submissionID: submissionID, candidate: candidate, videoURL: videoURL)
    }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?
    ) async -> LiftSubmission? {
        await submitWorkoutPR(candidate: candidate, exercise: exercise, workout: workout,
                              profile: profile, videoURL: videoURL, reservedSubmissionID: UUID())
    }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?,
        reservedSubmissionID: UUID
    ) async -> LiftSubmission? {
        attemptCount += 1
        submissionIDs.append(reservedSubmissionID)
        if remainingFailures > 0 {
            remainingFailures -= 1
            return nil
        }
        return await delegate.submitWorkoutPR(
            candidate: candidate,
            exercise: exercise,
            workout: workout,
            profile: profile,
            videoURL: videoURL,
            reservedSubmissionID: reservedSubmissionID
        )
    }


}

@MainActor
private final class FailOnceWorkoutMediaUploadService: MediaUploadService {
    private let delegate = MockMediaUploadService()
    private(set) var uploadAttempts = 0

    func uploadLiftVideo(
        localURL: URL,
        liftID: UUID,
        ownerID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        uploadAttempts += 1
        guard uploadAttempts > 1 else {
            throw LiftRankServiceError.server("Temporary upload failure")
        }
        return try await delegate.uploadLiftVideo(localURL: localURL, liftID: liftID, ownerID: ownerID, progress: progress)
    }

    func signedPlaybackURL(assetID: UUID) async throws -> URL {
        try await delegate.signedPlaybackURL(assetID: assetID)
    }
}

@MainActor
private final class SequencedWorkoutPRMediaUploadService: MediaUploadService {
    private var remainingFailures: Int
    private(set) var uploadLiftIDs: [UUID] = []

    init(remainingFailures: Int) {
        self.remainingFailures = remainingFailures
    }


    func uploadLiftVideo(
        localURL: URL,
        liftID: UUID,
        ownerID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        uploadLiftIDs.append(liftID)
        if remainingFailures > 0 {
            remainingFailures -= 1
            throw LiftRankServiceError.networkUnavailable
        }
        progress(1)
        return LiftMediaAsset(
            id: UUID(),
            ownerID: ownerID,
            storagePath: localURL.path,
            contentType: "video/quicktime",
            byteCount: 3,
            createdAt: .now
        )
    }

    func signedPlaybackURL(assetID: UUID) async throws -> URL {
        URL(fileURLWithPath: "/tmp/workout-pr-retry-playback.mov")
    }
}

@MainActor
private final class StaticLeaderboardService: LeaderboardService {
    let entriesToReturn: [LeaderboardEntry]
    private(set) var requestCount = 0

    init(entries: [LeaderboardEntry]) {
        entriesToReturn = entries
    }

    func entries(filters: LeaderboardFilters, verifiedOnly: Bool) async throws -> [LeaderboardEntry] {
        requestCount += 1
        return entriesToReturn
    }
}

@MainActor
private final class ToggleLiftService: LiftService {
    var submissionsToReturn: [LiftSubmission]
    var shouldFail = false
    private(set) var submissionsRequestCount = 0
    private(set) var requestedProfileID: UUID?
    private(set) var reportedLiftID: UUID?
    private(set) var reportedReason: LiftReportReason?
    private(set) var reportedNote: String?
    private(set) var removedIDs: [UUID] = []

    init(submissions: [LiftSubmission]) {
        submissionsToReturn = submissions
    }

    func submissions() async throws -> [LiftSubmission] {
        submissionsRequestCount += 1
        if shouldFail { throw LiftRankServiceError.server("Lifts unavailable") }
        return submissionsToReturn
    }

    func submissions(forUserID userID: UUID) async throws -> [LiftSubmission] {
        requestedProfileID = userID
        if shouldFail { throw LiftRankServiceError.server("Lifts unavailable") }
        return submissionsToReturn.filter { $0.userID == userID }
    }

    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission { submission }
    func removeSubmission(id: UUID) async throws { removedIDs.append(id) }
    func vote(liftID: UUID, vote: LiftVoteValue?) async throws {}
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws {
        reportedLiftID = liftID
        reportedReason = reason
        reportedNote = note
    }
}

@MainActor
private final class GatedLiftService: LiftService {
    var requestStarted = false
    private let submissionsToReturn: [LiftSubmission]
    private var continuation: CheckedContinuation<[LiftSubmission], Never>?

    init(submissions: [LiftSubmission]) {
        submissionsToReturn = submissions
    }

    func submissions() async throws -> [LiftSubmission] {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        continuation?.resume(returning: submissionsToReturn)
        continuation = nil
    }

    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission { submission }
    func vote(liftID: UUID, vote: LiftVoteValue?) async throws {}
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws {}
}

@MainActor
private final class GatedSubmitLiftService: LiftService {
    var requestStarted = false
    private var continuation: CheckedContinuation<LiftSubmission, Never>?
    private var pendingSubmission: LiftSubmission?

    func submissions() async throws -> [LiftSubmission] { [] }

    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission {
        requestStarted = true
        pendingSubmission = submission
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func vote(liftID: UUID, vote: LiftVoteValue?) async throws {}
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws {}

    func release() {
        guard let pendingSubmission else { return }
        continuation?.resume(returning: pendingSubmission)
        continuation = nil
        self.pendingSubmission = nil
    }
}

@MainActor
private final class GatedVerificationService: VerificationService {
    var requestStarted = false
    private var continuation: CheckedContinuation<LiftSubmission, Never>?
    private let updatedStatus: VerificationStatus

    init(updatedStatus: VerificationStatus) {
        self.updatedStatus = updatedStatus
    }

    func pendingSubmissions() async throws -> [LiftSubmission] { [] }

    func updateVerification(
        for lift: LiftSubmission,
        status: VerificationStatus,
        note: String?
    ) async throws -> LiftSubmission {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func moderate(liftID: UUID, decision: LiftModeratorDecision, note: String) async throws -> LiftSubmission {
        throw LiftRankServiceError.configurationMissing
    }

    func release(lift: LiftSubmission) {
        var updated = lift
        updated.verificationStatus = updatedStatus
        continuation?.resume(returning: updated)
        continuation = nil
    }
}

@MainActor
private final class GatedPlaybackMediaService: MediaUploadService {
    var requestStarted = false
    private var continuation: CheckedContinuation<URL, Never>?

    func uploadLiftVideo(
        localURL: URL,
        liftID: UUID,
        ownerID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        throw LiftRankServiceError.configurationMissing
    }

    func signedPlaybackURL(assetID: UUID) async throws -> URL {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release(url: URL = URL(fileURLWithPath: "/tmp/gated-playback.mov")) {
        continuation?.resume(returning: url)
        continuation = nil
    }
}

private struct FailingMediaUploadService: MediaUploadService {

    func uploadLiftVideo(
        localURL: URL,
        liftID: UUID,
        ownerID: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LiftMediaAsset {
        progress(0.5)
        throw LiftRankServiceError.networkUnavailable
    }

    func signedPlaybackURL(assetID: UUID) async throws -> URL {
        throw LiftRankServiceError.configurationMissing
    }
}

@MainActor
private final class WorkoutSyncServiceStub: WorkoutSyncService {
    var shouldFailDeletion = false
    var completedWorkoutSnapshots: [CompletedWorkoutSnapshot] = []
    private(set) var deletedIDs: [UUID] = []

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { [] }
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        completedWorkoutSnapshots.filter { since == nil || $0.completedAt > since! }
    }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {}
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {
        deletedIDs.append(id)
        if shouldFailDeletion { throw LiftRankServiceError.server("Deletion failed") }
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool { true }
}

@MainActor
private final class RecordingNotificationService: NotificationService {
    private(set) var markedIDs: [UUID] = []
    var response: [NotificationItem] = []
    var shouldFailRefresh = false
    var failedMarkID: UUID?

    func notifications(ownerID: UUID) async throws -> [NotificationItem] {
        if shouldFailRefresh { throw LiftRankServiceError.server("Notifications unavailable") }
        return response
    }
    func markRead(notificationID: UUID, ownerID: UUID) async throws {
        markedIDs.append(notificationID)
        if notificationID == failedMarkID { throw LiftRankServiceError.networkUnavailable }
    }
    func registerDevice(_ registration: PushDeviceRegistration) async throws {}
    func revokeDevice(deviceID: String, ownerID: UUID) async throws {}
}

@MainActor
private final class GatedLeaderboardService: LeaderboardService {
    private(set) var requests: [LeaderboardFilters] = []
    private var continuations: [CheckedContinuation<[LeaderboardEntry], Never>?] = []

    func entries(filters: LeaderboardFilters, verifiedOnly: Bool) async throws -> [LeaderboardEntry] {
        requests.append(filters)
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func release(request index: Int, entries: [LeaderboardEntry]) {
        continuations[index]?.resume(returning: entries)
        continuations[index] = nil
    }
}

private actor ComparisonReadFixture {
    let rpc: Data
    let rows: [UUID: Data]
    let validationStatus: Int
    private(set) var batches: [Set<UUID>] = []

    init(rpc: Data, rows: [UUID: Data], validationStatus: Int = 200) {
        self.rpc = rpc
        self.rows = rows
        self.validationStatus = validationStatus
    }

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer captured-viewer")
        if url.lastPathComponent == "get_lift_comparison_records" {
            return (rpc, try response(url, status: 200))
        }
        XCTAssertEqual(url.lastPathComponent, "lift_submissions")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let filter = try XCTUnwrap(components?.queryItems?.first { $0.name == "id" }?.value)
        let ids = Set(filter.dropFirst(4).dropLast().split(separator: ",").compactMap { UUID(uuidString: String($0)) })
        batches.append(ids)
        if validationStatus != 200 {
            return (Data(#"{"code":"42501","message":"Access changed"}"#.utf8), try response(url, status: validationStatus))
        }
        let payload = "[" + ids.compactMap { rows[$0].map { String(decoding: $0, as: UTF8.self) } }.joined(separator: ",") + "]"
        return (Data(payload.utf8), try response(url, status: 200))
    }

    private func response(_ url: URL, status: Int) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
    }
}

@MainActor
private final class GatedPresentationAuthentication: AuthenticationService {
    let isConfigured = true
    let isDemoMode = false
    let session: AccountSession
    private var responses: [CheckedContinuation<UUID?, Error>?] = []

    init(userID: UUID) { session = AccountSession(userID: userID, email: nil, expiresAt: nil) }

    var requestCount: Int { responses.count }

    func verifiedViewerID() async throws -> UUID? {
        try await withCheckedThrowingContinuation { responses.append($0) }
    }

    func release(_ index: Int, with result: Result<UUID?, Error>) {
        responses[index]?.resume(with: result)
        responses[index] = nil
    }

    func restoreSession() async throws -> AccountSession? { session }
    func signUp(email: String, password: String) async throws -> AccountSession { session }
    func signIn(email: String, password: String) async throws -> AccountSession { session }
    func requestPasswordReset(email: String) async throws {}
    func signOut() async throws {}
#if DEBUG
    func signInDemo() async throws -> UserProfile { MockData.demoProfile }
#endif
}

final class RankingCalculatorTests: XCTestCase {
    @MainActor
    func testForegroundVerificationFailureAndLateSuccessPreserveTheWorkoutDraft() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = repository.currentProfile.id
        let auth = GatedPresentationAuthentication(userID: userID)
        let unavailable = UnavailableAccountDataService()
        let app = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: auth, profile: unavailable, gyms: unavailable,
            gymMemberships: unavailable, exercises: unavailable
        ))
        app.sessionStore.updateSession(auth.session)
        app.sessionStore.transition(to: .authenticated)
        let draft = repository.startFreestyleWorkout(
            name: "Evening workout", gymID: nil, bodyweight: 185, unit: .pounds, historyDate: nil, at: .now
        )
        XCTAssertNotNil(draft)

        app.setRemotePresentationActive(true)
        while auth.requestCount < 1 { await Task.yield() }
        auth.release(0, with: .failure(LiftRankServiceError.networkUnavailable))
        while app.remotePresentationError == nil { await Task.yield() }
        XCTAssertFalse(app.canPresentRemoteData)
        XCTAssertEqual(app.accountStatus, .authenticated)
        XCTAssertEqual(app.activeWorkout?.id, draft?.id)

        let retry = Task { await app.verifyRemotePresentation() }
        while auth.requestCount < 2 { await Task.yield() }
        app.setRemotePresentationActive(false)
        app.setRemotePresentationActive(true)
        while auth.requestCount < 3 { await Task.yield() }

        auth.release(1, with: .success(userID))
        await retry.value
        XCTAssertFalse(app.canPresentRemoteData)
        XCTAssertEqual(app.activeWorkout?.id, draft?.id)

        auth.release(2, with: .success(userID))
        while !app.canPresentRemoteData { await Task.yield() }
        XCTAssertNil(app.remotePresentationError)
        XCTAssertEqual(app.activeWorkout?.id, draft?.id)
    }

    @MainActor
    private func makePlannedRepository(
        workoutPersistenceStore: InMemoryWorkoutPersistenceStore? = nil
    ) -> DemoRepository {
        let repository = DemoRepository(
            workoutPersistenceStore: workoutPersistenceStore ?? InMemoryWorkoutPersistenceStore()
        )
        let seed = PersonalWorkoutPlanCatalog.makeSeed(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        repository.workoutPlans = [seed.plan]
        repository.workoutPhases = seed.phases
        repository.workoutWeeks = seed.weeks
        repository.workoutSessions = seed.sessions
        repository.workoutPrescriptions = seed.prescriptions
        repository.persistWorkoutSnapshot()
        return repository
    }

    @MainActor
    private func makePlannedAppState() -> AppState {
        let repository = makePlannedRepository()
        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        appState.selectedWorkoutPlanID = repository.workoutPlans[0].id
        return appState
    }

    @MainActor
    func testPlannedSessionOutcomesPersistForSkippedAndRestDays() {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let session = repository.workoutSessions[0]

        repository.setWorkoutSessionOutcome(session, outcome: .skipped)
        XCTAssertEqual(repository.workoutSessions.first(where: { $0.id == session.id })?.outcome, .skipped)

        repository.setWorkoutSessionOutcome(session, outcome: .rest)
        repository.persistWorkoutSnapshot()
        let restored = DemoRepository(workoutPersistenceStore: persistence)

        XCTAssertEqual(restored.workoutSessions.first(where: { $0.id == session.id })?.outcome, .rest)
    }

    @MainActor
    func testWorkoutTodayReminderDateUsesLocalDayAndRejectsInvalidMinutes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 12)))

        let reminder = try XCTUnwrap(WorkoutTodayReminderScheduler.reminderDate(
            on: day, minutesAfterMidnight: 9 * 60 + 35, calendar: calendar
        ))
        XCTAssertTrue(calendar.isDate(reminder, inSameDayAs: day))
        XCTAssertEqual(calendar.component(.hour, from: reminder), 9)
        XCTAssertEqual(calendar.component(.minute, from: reminder), 35)
        XCTAssertEqual(calendar.component(.second, from: reminder), 0)
        XCTAssertNil(WorkoutTodayReminderScheduler.reminderDate(on: day, minutesAfterMidnight: -1, calendar: calendar))
        XCTAssertNil(WorkoutTodayReminderScheduler.reminderDate(on: day, minutesAfterMidnight: 1_440, calendar: calendar))
    }

    @MainActor
    func testMissedWorkoutRemindersAreOptInNextCalendarDayOrderedAndCapped() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let sessionDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        let referenceDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 8)))
        let session = (date: sessionDate, name: "Leg day")

        let disabled = WorkoutTodayReminderScheduler.upcomingReminders(
            dayEnabled: false, missedEnabled: false, sessions: [session], minutesAfterMidnight: 9 * 60,
            referenceDate: referenceDate, calendar: calendar
        )
        XCTAssertTrue(disabled.isEmpty)

        let dayOnly = WorkoutTodayReminderScheduler.upcomingReminders(
            dayEnabled: true, missedEnabled: false, sessions: [session], minutesAfterMidnight: 9 * 60,
            referenceDate: referenceDate, calendar: calendar
        )
        XCTAssertEqual(dayOnly.count, 1)
        XCTAssertFalse(dayOnly[0].missed)
        XCTAssertTrue(calendar.isDate(dayOnly[0].date, inSameDayAs: sessionDate))

        let missedOnly = WorkoutTodayReminderScheduler.upcomingReminders(
            dayEnabled: false, missedEnabled: true, sessions: [session], minutesAfterMidnight: 9 * 60,
            referenceDate: referenceDate, calendar: calendar
        )
        XCTAssertEqual(missedOnly.count, 1)
        XCTAssertTrue(missedOnly[0].missed)
        XCTAssertEqual(calendar.component(.day, from: missedOnly[0].date), 8)
        XCTAssertEqual(calendar.component(.hour, from: missedOnly[0].date), 9)
        XCTAssertEqual(missedOnly[0].date.timeIntervalSince(dayOnly[0].date), 23 * 60 * 60, accuracy: 1)

        let both = WorkoutTodayReminderScheduler.upcomingReminders(
            dayEnabled: true, missedEnabled: true, sessions: [session], minutesAfterMidnight: 9 * 60,
            referenceDate: referenceDate, calendar: calendar
        )
        XCTAssertEqual(both.map(\.missed), [false, true])

        let manySessions = try (0..<30).map { index -> (date: Date, name: String) in
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: index * 2, to: sessionDate))
            return (date, "Plan \(index)")
        }
        let capped = WorkoutTodayReminderScheduler.upcomingReminders(
            dayEnabled: true, missedEnabled: true, sessions: manySessions, minutesAfterMidnight: 9 * 60,
            referenceDate: referenceDate, calendar: calendar
        )
        XCTAssertEqual(capped.count, 48)
        XCTAssertEqual(capped.map(\.date), capped.map(\.date).sorted())
        XCTAssertEqual(capped.prefix(2).map { "\($0.name):\($0.missed)" }, ["Plan 0:false", "Plan 0:true"])
        XCTAssertEqual(capped.last.map { "\($0.name):\($0.missed)" }, "Plan 23:true")

        for invalidMinutes in [-1, 1_440] {
            XCTAssertTrue(WorkoutTodayReminderScheduler.upcomingReminders(
                dayEnabled: true, missedEnabled: true, sessions: [session], minutesAfterMidnight: invalidMinutes,
                referenceDate: referenceDate, calendar: calendar
            ).isEmpty)
        }
    }

    @MainActor
    func testMissedWorkoutReminderOptInDoesNotCarryAcrossAccountSwitch() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)

        appState.setMissedWorkoutRemindersEnabled(true)
        XCTAssertTrue(repository.workoutPreferences.missedWorkoutRemindersEnabled == true)
        appState.setWorkoutDayRemindersEnabled(true)
        XCTAssertTrue(repository.workoutPreferences.workoutDayRemindersEnabled == true)

        var switchedProfile = repository.currentProfile
        switchedProfile.id = UUID()
        repository.currentProfile = switchedProfile

        XCTAssertNil(appState.workoutPreferences.missedWorkoutRemindersEnabled)
        XCTAssertNil(appState.workoutPreferences.workoutDayRemindersEnabled)
        XCTAssertNil(repository.workoutPreferences.missedWorkoutRemindersEnabled)
        XCTAssertNil(repository.workoutPreferences.workoutDayRemindersEnabled)
    }

    @MainActor
    func testSuggestedRescheduleDateStaysInCycleSkipsOccupiedDaysAndHonorsProtectedAndQueuedPlans() throws {
        let calendar = Calendar.current
        let weekStart = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now)?.start)
        let referenceDate = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: weekStart))
        func weekdayName(_ date: Date) -> String {
            let weekday = calendar.component(.weekday, from: date)
            return calendar.weekdaySymbols[weekday - 1]
        }
        func makeState(startDate: Date) throws -> (AppState, DemoRepository, WorkoutSession, WorkoutWeek) {
            let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
            let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first { $0.sessions.count >= 2 })
            let plan = repository.startWorkoutProgram(
                template: template, startDate: startDate, scheduledWeekdays: template.sessions.map(\.dayIndex),
                method: .fixed, preferredUnit: .kilograms, trainingMaxKilograms: [:]
            )
            let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 1 })
            let sessions = repository.workoutSessions.filter { $0.weekID == week.id }.sorted { $0.order < $1.order }
            let missed = try XCTUnwrap(sessions.first)
            XCTAssertGreaterThanOrEqual(sessions.count, 2)
            var scheduledMissed = missed
            scheduledMissed.day = weekdayName(calendar.date(byAdding: .day, value: 1, to: startDate)!)
            repository.updateWorkoutSession(scheduledMissed)
            for var occupied in sessions.dropFirst() {
                occupied.day = weekdayName(calendar.date(byAdding: .day, value: 2, to: startDate)!)
                repository.updateWorkoutSession(occupied)
            }
            let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
            appState.selectedWorkoutPlanID = plan.id
            return (appState, repository, scheduledMissed, week)
        }

        let (appState, repository, missedSession, _) = try makeState(startDate: weekStart)
        let expectedDate = try XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: weekStart))
        XCTAssertEqual(appState.suggestedRescheduleDate(for: missedSession, referenceDate: referenceDate), expectedDate)
        XCTAssertTrue(appState.rescheduleWorkoutSession(missedSession, day: weekdayName(expectedDate)))
        XCTAssertEqual(repository.workoutSessions.first { $0.id == missedSession.id }?.day, weekdayName(expectedDate))
        XCTAssertEqual(appState.scheduledPlanSessions(on: expectedDate).map(\.session.id), [missedSession.id])

        let (expiredState, _, expiredSession, _) = try makeState(
            startDate: calendar.date(byAdding: .day, value: -14, to: weekStart)!
        )
        XCTAssertNil(expiredState.suggestedRescheduleDate(for: expiredSession, referenceDate: .now))

        let (protectedState, protectedRepository, protectedSession, _) = try makeState(startDate: weekStart)
        protectedRepository.setWorkoutSessionOutcome(protectedSession, outcome: .skipped)
        XCTAssertNil(protectedState.suggestedRescheduleDate(for: protectedSession, referenceDate: referenceDate))

        let (queuedState, queuedRepository, queuedSession, _) = try makeState(startDate: weekStart)
        var queuedPlan = try XCTUnwrap(queuedRepository.workoutPlans.first)
        queuedPlan.queueEnabled = true
        queuedRepository.updateWorkoutPlan(queuedPlan)
        XCTAssertNil(queuedState.suggestedRescheduleDate(for: queuedSession, referenceDate: referenceDate))
    }

    @MainActor
    func testStartingSkippedSessionClearsItsOutcome() throws {
        let repository = makePlannedRepository()
        let session = try XCTUnwrap(repository.workoutSessions.first)
        repository.setWorkoutSessionOutcome(session, outcome: .skipped)
        let skippedSession = try XCTUnwrap(repository.workoutSessions.first(where: { $0.id == session.id }))
        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        appState.selectedWorkoutPlanID = try XCTUnwrap(repository.workoutPlans.first?.id)

        XCTAssertTrue(appState.startWorkout(skippedSession))
        XCTAssertNil(repository.workoutSessions.first(where: { $0.id == session.id })?.outcome)
    }

    @MainActor
    func testSkippedPlannedSessionsDoNotResurfaceAsMissed() {
        let repository = makePlannedRepository()
        let sessions = repository.workoutSessions
            .filter { $0.weekID == repository.workoutWeeks[0].id }
            .sorted { $0.order < $1.order }
        XCTAssertGreaterThanOrEqual(sessions.count, 2)

        repository.setWorkoutSessionOutcome(sessions[0], outcome: .skipped)
        repository.setWorkoutSessionOutcome(sessions[1], outcome: .rest)

        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        appState.selectedWorkoutPlanID = repository.workoutPlans[0].id

        let calendar = Calendar.current
        let weekStart = try! XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now)?.start)
        let afterSecondSession = try! XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: weekStart))

        XCTAssertNil(appState.missedScheduledWorkout(referenceDate: afterSecondSession))
    }

    @MainActor
    func testWorkoutPlanDoesNotShowMissedSessionBeforePlanCreation() throws {
        let repository = makePlannedRepository()
        var plan = try XCTUnwrap(repository.workoutPlans.first)
        let calendar = Calendar.current
        let weekStart = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now)?.start)
        let startDate = try XCTUnwrap(calendar.date(byAdding: .day, value: 6, to: weekStart))
        plan.createdAt = startDate
        repository.workoutPlans[0] = plan
        repository.workoutPlanProgressionSettings.removeAll { $0.planID == plan.id }
        let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id })
        let sessionIndex = try XCTUnwrap(repository.workoutSessions.firstIndex { $0.weekID == week.id })
        repository.workoutSessions[sessionIndex].day = calendar.weekdayName(for: calendar.firstWeekday)

        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        appState.selectedWorkoutPlanID = plan.id
        let afterStart = try XCTUnwrap(calendar.date(byAdding: .day, value: 7, to: weekStart))

        XCTAssertNil(appState.missedScheduledWorkout(referenceDate: afterStart))
    }

    @MainActor
    func testBackfillPickerOnlyReturnsUnresolvedSessionsForSelectedDate() {
        let repository = makePlannedRepository()
        let sessions = repository.workoutSessions
            .filter { $0.weekID == repository.workoutWeeks[0].id }
            .sorted { $0.order < $1.order }
        let session = sessions[0]
        let unresolvedSession = sessions[1]
        repository.setWorkoutSessionOutcome(session, outcome: .skipped)

        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        appState.selectedWorkoutPlanID = repository.workoutPlans[0].id

        let calendar = Calendar.current
        let weekStart = try! XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now)?.start)
        let weekday = try! XCTUnwrap(calendar.weekdaySymbols.firstIndex {
            $0.caseInsensitiveCompare(session.day) == .orderedSame
        })
        let sessionDate = try! XCTUnwrap(calendar.date(byAdding: .day, value: weekday, to: weekStart))

        XCTAssertTrue(appState.scheduledPlanSessions(on: sessionDate).isEmpty)

        let unresolvedWeekday = try! XCTUnwrap(calendar.weekdaySymbols.firstIndex {
            $0.caseInsensitiveCompare(unresolvedSession.day) == .orderedSame
        })
        let unresolvedDate = try! XCTUnwrap(calendar.date(byAdding: .day, value: unresolvedWeekday, to: weekStart))
        XCTAssertEqual(appState.scheduledPlanSessions(on: unresolvedDate).map(\.session.id), [unresolvedSession.id])
    }

    func testLeaderboardMovementPresentation() {
        XCTAssertEqual(LeaderboardMovementPresentation(4), .up(4))
        XCTAssertEqual(LeaderboardMovementPresentation(-3), .down(3))
        XCTAssertEqual(LeaderboardMovementPresentation(0), .unavailable)
    }

    func testLeaderboardAgeGroupsExcludeHiddenProfilesAndRetainLegacyRanges() {
        var hiddenProfile = MockData.emptyProfile
        hiddenProfile.ageGroup = "  hIdDeN "
        var legacyProfile = MockData.emptyProfile
        legacyProfile.ageGroup = "25-34"

        let groups = LeaderboardAgeGroupPresentation.groups(from: [hiddenProfile, legacyProfile])

        XCTAssertFalse(groups.contains { $0.caseInsensitiveCompare("Hidden") == .orderedSame })
        XCTAssertEqual(groups, MockData.standardAgeGroups + ["25-34"])
    }

    func testEpleyOneRepMaxCalculation() {
        XCTAssertEqual(RankingCalculator.epleyOneRepMax(weight: 225, repetitions: 5), 262.5, accuracy: 0.001)
        XCTAssertEqual(RankingCalculator.epleyOneRepMax(weight: 315, repetitions: 1), 315, accuracy: 0.001)
    }

    func testSubmittedCanonicalDeadliftFeedsStrengthProgress() {
        var lift = makeLift(userID: UUID(), weight: 315, exerciseID: "conventional-deadlift")
        lift.competitiveMovement = .conventionalDeadlift

        let performances = RankingCalculator.strengthPerformances(fromSubmissions: [lift])

        XCTAssertEqual(performances.count, 1)
        XCTAssertEqual(performances.first?.exerciseID, "deadlift")
        XCTAssertEqual(performances.first?.estimatedOneRepMaxKilograms ?? 0, RankingCalculator.poundsToKilograms(315), accuracy: 0.001)
    }

    func testPlateauRequiresThreeWorkoutsWithoutStrengthOrVolumeProgress() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let performances = [
            plateauPerformance(date: now, weight: 100, reps: 8, volume: 2_400),
            plateauPerformance(date: now.addingTimeInterval(-86_400), weight: 100, reps: 8, volume: 2_400),
            plateauPerformance(date: now.addingTimeInterval(-172_800), weight: 100, reps: 8, volume: 2_400)
        ]

        XCTAssertTrue(RankingCalculator.isPlateau(performances: performances))
        XCTAssertFalse(RankingCalculator.isPlateau(performances: Array(performances.prefix(2))))
    }

    func testPlateauClearsWhenStrengthOrVolumeImproves() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let baseline = plateauPerformance(date: now.addingTimeInterval(-172_800), weight: 100, reps: 8, volume: 2_400)
        let unchanged = plateauPerformance(date: now.addingTimeInterval(-86_400), weight: 100, reps: 8, volume: 2_400)
        let stronger = plateauPerformance(date: now, weight: 102.5, reps: 8, volume: 2_400)
        let moreVolume = plateauPerformance(date: now, weight: 100, reps: 8, volume: 2_500)

        XCTAssertFalse(RankingCalculator.isPlateau(performances: [stronger, unchanged, baseline]))
        XCTAssertFalse(RankingCalculator.isPlateau(performances: [moreVolume, unchanged, baseline]))
    }

    private func plateauPerformance(date: Date, weight: Double, reps: Int, volume: Double) -> PlateauPerformance {
        PlateauPerformance(
            id: UUID(),
            workoutID: UUID(),
            performedAt: date,
            weightKilograms: weight,
            repetitions: reps,
            estimatedOneRepMaxKilograms: RankingCalculator.epleyOneRepMax(weight: weight, repetitions: reps),
            volumeKilograms: volume
        )
    }

    func testPoundsToKilogramsConversion() {
        XCTAssertEqual(RankingCalculator.poundsToKilograms(220.46226218), 100, accuracy: 0.001)
    }

    func testWeightClassAssignment() {
        let weightClass = RankingCalculator.weightClass(for: 210, sexCategory: .male, classes: WeightClassCatalog.all)
        XCTAssertEqual(weightClass?.id, "usapl-m-100")
    }

    func testUSAPLWeightClassBoundaries() {
        XCTAssertEqual(RankingCalculator.weightClass(for: RankingCalculator.kilogramsToPounds(44), sexCategory: .female, classes: WeightClassCatalog.all)?.id, "usapl-f-44")
        XCTAssertEqual(RankingCalculator.weightClass(for: RankingCalculator.kilogramsToPounds(44.01), sexCategory: .female, classes: WeightClassCatalog.all)?.id, "usapl-f-48")
        XCTAssertEqual(RankingCalculator.weightClass(for: RankingCalculator.kilogramsToPounds(100.01), sexCategory: .female, classes: WeightClassCatalog.all)?.id, "usapl-f-100-plus")
        XCTAssertEqual(RankingCalculator.weightClass(for: RankingCalculator.kilogramsToPounds(52), sexCategory: .male, classes: WeightClassCatalog.all)?.id, "usapl-m-52")
        XCTAssertEqual(RankingCalculator.weightClass(for: RankingCalculator.kilogramsToPounds(140.01), sexCategory: .male, classes: WeightClassCatalog.all)?.id, "usapl-m-140-plus")
    }

    func testBodyweightMultiple() {
        XCTAssertEqual(RankingCalculator.bodyweightMultiple(oneRepMax: 495, bodyweight: 210), 2.357, accuracy: 0.001)
    }

    func testStrengthTierRequiresAllThreeLifts() {
        let summary = RankingCalculator.strengthTierSummary(
            performances: [
                StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 150),
                StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 100)
            ],
            bodyweightKilograms: 100,
            sexCategory: .male
        )

        XCTAssertEqual(summary.overallTier, .unranked)
        XCTAssertEqual(summary.completedRequiredLiftCount, 2)
        XCTAssertEqual(summary.requiredLiftCount, 3)
    }

    func testStrengthTierUsesWeakestRequiredLift() {
        let summary = RankingCalculator.strengthTierSummary(
            performances: [
                StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 200),
                StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 100),
                StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 225)
            ],
            bodyweightKilograms: 100,
            sexCategory: .male
        )

        XCTAssertEqual(summary.overallTier, .intermediate)
        XCTAssertEqual(summary.liftProgress.first { $0.exerciseID == "squat" }?.currentTier, .advanced)
        XCTAssertEqual(summary.liftProgress.first { $0.exerciseID == "bench" }?.currentTier, .intermediate)
    }

    func testStrengthTierProgressIsClamped() {
        let summary = RankingCalculator.strengthTierSummary(
            performances: [
                StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 400),
                StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 300),
                StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 450)
            ],
            bodyweightKilograms: 100,
            sexCategory: .male
        )

        XCTAssertEqual(summary.overallTier, .legend)
        XCTAssertTrue(summary.liftProgress.allSatisfy { $0.progressToNextTier == 1 })
    }

    func testStrengthTierSummaryReportsOnlyAdvancedLifts() {
        let previous = RankingCalculator.strengthTierSummary(
            performances: [
                StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 100),
                StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 75),
                StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 125)
            ],
            bodyweightKilograms: 100,
            sexCategory: .male
        )
        let projected = RankingCalculator.strengthTierSummary(
            performances: [
                StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 150),
                StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 75),
                StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 125)
            ],
            bodyweightKilograms: 100,
            sexCategory: .male
        )

        XCTAssertEqual(projected.advancedLifts(comparedTo: previous).map(\.exerciseID), ["squat"])
    }

    @MainActor
    func testStrengthTierAchievementsUseCanonicalRankingExerciseIDs() {
        let repository = DemoRepository()
        repository.lifts = []
        repository.achievementUnlocks = []
        repository.currentProfile.bodyweightPounds = RankingCalculator.kilogramsToPounds(100)
        repository.currentProfile.sexCategory = .male
        let standards: [(String, Double)] = [("squat", 75), ("bench", 50), ("deadlift", 100)]
        repository.completedWorkouts = standards.map { exerciseID, kilograms in
            var workout = makeCompletedWorkout(completedAt: .now)
            workout.exercises[0].rankingExerciseID = exerciseID
            workout.sets[0].weight = kilograms
            workout.sets[0].reps = 1
            workout.sets[0].recordedUnit = .kilograms
            return workout
        }

        repository.refreshAchievementUnlocks()

        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "Novice Rival" })
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title == "Beginner Rival" })
    }

    func testPowerliftingTotal() {
        XCTAssertEqual(RankingCalculator.powerliftingTotal(bench: 245, squat: 275, deadlift: 495), 1015)
    }

    func testRelativeTotal() {
        XCTAssertEqual(RankingCalculator.relativeTotal(total: 1015, bodyweight: 210), 4.833, accuracy: 0.001)
    }

    func testProgressPercentage() {
        XCTAssertEqual(RankingCalculator.progressPercentage(currentPersonalRecord: 315, previousPersonalRecord: 300), 5, accuracy: 0.001)
    }

    func testOverallScore() {
        XCTAssertEqual(RankingCalculator.overallScore(relativeStrength: 80, absoluteStrength: 70, recentProgress: 50), 71, accuracy: 0.001)
    }

    @MainActor
    func testCompetitionRefreshPreservesLoadedProductionLiftsWhenServerFails() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let productionLifts = [makeLift(userID: repository.currentProfile.id, weight: 405)]
        let service = ToggleLiftService(submissions: productionLifts)
        let store = CompetitionStore(repository: repository, liftService: service)

        let initialRefreshSucceeded = await store.refreshProductionData()
        XCTAssertTrue(initialRefreshSucceeded)
        XCTAssertEqual(repository.lifts, productionLifts)

        service.shouldFail = true
        let forcedRefreshSucceeded = await store.refreshProductionData(force: true)
        XCTAssertFalse(forcedRefreshSucceeded)

        XCTAssertEqual(repository.lifts, productionLifts)
    }

    @MainActor
    func testCompetitionRefreshReusesRecentProductionDataUnlessForced() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = ToggleLiftService(submissions: [])
        var currentDate = Date(timeIntervalSince1970: 1_800_000_000)
        let store = CompetitionStore(
            repository: repository,
            liftService: service,
            now: { currentDate }
        )

        let initialRefreshSucceeded = await store.refreshProductionData()
        XCTAssertTrue(initialRefreshSucceeded)
        await store.refreshProductionData()
        XCTAssertEqual(service.submissionsRequestCount, 1)

        await store.refreshProductionData(force: true)
        XCTAssertEqual(service.submissionsRequestCount, 2)

        currentDate.addTimeInterval(31)
        await store.refreshProductionData()
        XCTAssertEqual(service.submissionsRequestCount, 2)

        currentDate.addTimeInterval(270)
        await store.refreshProductionData()
        XCTAssertEqual(service.submissionsRequestCount, 3)
    }

    @MainActor
    func testLeaderboardCacheRefreshesForForcedRefreshExpiryAccountAndFilterChanges() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = StaticLeaderboardService(entries: [])
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = CompetitionStore(repository: repository, liftService: ToggleLiftService(submissions: []),
                                     leaderboardService: service, now: { date })
        await store.refreshProductionData()
        await store.refreshLeaderboard()
        XCTAssertEqual(service.requestCount, 1)
        await store.refreshLeaderboard(force: true)
        XCTAssertEqual(service.requestCount, 2)
        date.addTimeInterval(299)
        await store.refreshLeaderboard()
        XCTAssertEqual(service.requestCount, 2)
        date.addTimeInterval(1)
        await store.refreshLeaderboard()
        XCTAssertEqual(service.requestCount, 3)
        var profile = repository.currentProfile
        profile.id = UUID()
        repository.currentProfile = profile
        await store.refreshLeaderboard()
        XCTAssertEqual(service.requestCount, 4)
        store.filters.exerciseID = "bench"
        await store.refreshLeaderboard()
        XCTAssertEqual(service.requestCount, 5)
    }

    @MainActor
    func testCompetitionReportTargetsAnotherAthletesLift() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let lift = makeLift(userID: UUID(), weight: 315)
        let service = ToggleLiftService(submissions: [])
        let store = CompetitionStore(repository: repository, liftService: service)

        let submitted = await store.report(lift, reason: .incorrectWeight, note: "Displayed weight is incorrect")

        XCTAssertTrue(submitted)
        XCTAssertEqual(service.reportedLiftID, lift.id)
        XCTAssertEqual(service.reportedReason, .incorrectWeight)
        XCTAssertEqual(service.reportedNote, "Displayed weight is incorrect")
    }

    @MainActor
    func testCompetitionRefreshClearsPreviousUsersProductionLifts() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let firstUserID = repository.currentProfile.id
        let productionLifts = [makeLift(userID: firstUserID, weight: 405)]
        let service = ToggleLiftService(submissions: productionLifts)
        let store = CompetitionStore(repository: repository, liftService: service)

        await store.refreshProductionData()
        XCTAssertEqual(repository.lifts, productionLifts)
        store.lastSubmissionResult = productionLifts.first

        repository.currentProfile.id = UUID()
        XCTAssertNotEqual(repository.currentProfile.id, firstUserID)
        repository.achievementUnlocks = [AchievementUnlock(id: "old", title: "Old award", unlockedAt: .now)]
        repository.rankingHistory = [RankingHistorySnapshot(id: UUID(), capturedAt: .now, globalTotalRank: 1, gymTotalRank: 1)]
        service.shouldFail = true
        await store.refreshProductionData()

        XCTAssertTrue(repository.lifts.isEmpty)
        XCTAssertTrue(repository.achievementUnlocks.isEmpty)
        XCTAssertTrue(repository.rankingHistory.isEmpty)
        XCTAssertNil(store.remoteLeaderboardEntries)
        XCTAssertNil(store.lastSubmissionResult)
        XCTAssertNil(store.leaderboardError)
        XCTAssertEqual(store.uploadProgress, 0)
    }

    @MainActor
    func testCompetitionRefreshDoesNotApplyPreviousUsersResponse() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedLiftService(submissions: [
            makeLift(userID: repository.currentProfile.id, weight: 405)
        ])
        let store = CompetitionStore(repository: repository, liftService: service)
        let refresh = Task { await store.refreshProductionData() }

        while !service.requestStarted {
            await Task.yield()
        }
        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newUsersLift = makeLift(userID: newUserID, weight: 225)
        repository.lifts = [newUsersLift]
        let newUsersUnlock = AchievementUnlock(id: "new", title: "New award", unlockedAt: .now)
        repository.achievementUnlocks = [newUsersUnlock]
        service.release()
        await refresh.value

        XCTAssertEqual(repository.lifts, [newUsersLift])
        XCTAssertEqual(repository.achievementUnlocks, [newUsersUnlock])
        XCTAssertNil(store.remoteLeaderboardEntries)
    }

    @MainActor
    func testOverallScoreDoesNotAddProgressForUserWithNoLifts() {
        let repository = DemoRepository()
        repository.currentProfile = MockData.emptyProfile
        repository.lifts = []
        let store = CompetitionStore(repository: repository)

        XCTAssertEqual(store.overallScore, 0, accuracy: 0.001)
        XCTAssertEqual(RankingFormatting.strengthTier(for: store.overallScore).label, "Beginner")
    }

    func testRepetitionTrendUsesHighestRepsAndKeepsSourceSet() throws {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        let sourceID = UUID()
        let workoutID = UUID()
        let points = [
            ExerciseProgressPoint(id: UUID(), date: day, weight: 100, reps: 8, unit: .pounds),
            ExerciseProgressPoint(id: sourceID, date: day, weight: 0, reps: 18, unit: .kilograms, workoutID: workoutID),
            ExerciseProgressPoint(id: UUID(), date: day, weight: 0, reps: 0, unit: .kilograms)
        ]
        let result = ExerciseProgressSeries.dailyHighestRepetitions(from: points)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.reps, 18)
        XCTAssertEqual(result.first?.id, sourceID)
        XCTAssertEqual(result.first?.workoutID, workoutID)
        XCTAssertEqual(ExerciseProgressSeries.dailyHighestRepetitions(from: []).count, 0)
    }

    func testExerciseProgressChartKeepsOnlyHighestSetPerDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let firstDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 18, hour: 8)))
        let laterFirstDay = try XCTUnwrap(calendar.date(byAdding: .hour, value: 12, to: firstDay))
        let secondDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: firstDay))
        let lightID = UUID()
        let heavyID = UUID()
        let nextDayID = UUID()
        let mixedUnitID = UUID()
        let sourceWorkoutID = UUID()
        let nextWorkoutID = UUID()

        let result = ExerciseProgressSeries.dailyHighest(from: [
            ExerciseProgressPoint(id: lightID, date: firstDay, weight: 11, reps: 15, unit: .pounds),
            ExerciseProgressPoint(id: heavyID, date: laterFirstDay, weight: 22, reps: 8, unit: .pounds, workoutID: sourceWorkoutID),
            ExerciseProgressPoint(id: mixedUnitID, date: laterFirstDay, weight: 10, reps: 1, unit: .kilograms, workoutID: sourceWorkoutID),
            ExerciseProgressPoint(id: nextDayID, date: secondDay, weight: 16.5, reps: 10, unit: .pounds, workoutID: nextWorkoutID)
        ], calendar: calendar)

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].id, mixedUnitID)
        XCTAssertEqual(result[0].weight, 10)
        XCTAssertEqual(result[0].unit, .kilograms)
        XCTAssertEqual(result[0].date, calendar.startOfDay(for: firstDay))
        XCTAssertEqual(result[0].workoutID, sourceWorkoutID)
        XCTAssertEqual(result[1].id, nextDayID)
        XCTAssertEqual(result[1].workoutID, nextWorkoutID)
    }

    @MainActor
    func testProgressComparesCompleteHighRepSequencesAndKeepsMissingRPEUnknown() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        var earlier = makeCompletedWorkout(completedAt: now.addingTimeInterval(-172_800))
        var latest = makeCompletedWorkout(completedAt: now)
        for (workout, reps) in [(earlier, [15, 13, 12]), (latest, [15, 15, 14])] {
            var attempt = workout
            attempt.exercises[0].exerciseID = "dumbbell_seated_lateral_raise"
            attempt.exercises[0].targetSets = 3
            attempt.exercises[0].targetReps = workout.id == earlier.id ? "12–15" : "12-15"
            let original = attempt.sets[0]
            attempt.sets = reps.enumerated().reversed().map { index, reps in
                var set = original
                set.id = UUID()
                set.setNumber = index + 1
                set.reps = reps
                set.weight = workout.id == earlier.id ? 10 : RankingCalculator.kilogramsToPounds(10)
                set.recordedUnit = workout.id == earlier.id ? .kilograms : .pounds
                if workout.id == latest.id && index == 1 { set.rpe = nil }
                return set
            }
            if workout.id == earlier.id { earlier = attempt } else { latest = attempt }
        }
        var warmup = latest.sets[0]
        warmup.id = UUID()
        warmup.isWarmup = true
        latest.sets.append(warmup)
        repository.completedWorkouts = [latest, earlier]
        let store = TrainingProgressStore(repository: repository)
        let history = store.exercisePerformances(since: earlier.completedAt)["dumbbell_seated_lateral_raise"]
        let comparison = try XCTUnwrap(history?.periodComparison)

        XCTAssertEqual(comparison.latest.sets.compactMap(\.reps), [15, 15, 14])
        XCTAssertEqual(comparison.latest.prescribedReps, 12...15)
        XCTAssertTrue(comparison.earlier.matchesPrescription(of: comparison.latest))
        XCTAssertEqual(comparison.latest.change(from: comparison.earlier), .reps(4, atSameLoad: true))
        XCTAssertEqual(comparison.latest.effortComparison(with: comparison.earlier), "RPE incomplete or unrecorded")
        XCTAssertNil(comparison.latest.estimatedOneRepMaxKilograms)
        XCTAssertNil(ExerciseProgressSeries.repRangeBounds("30-60 sec/side"))
        XCTAssertEqual(ExerciseProgressSeries.repRangeBounds("3"), 3...3)

        latest.sets[0].isComplete = false
        repository.completedWorkouts = [earlier, latest]
        let partial = try XCTUnwrap(store.exercisePerformances(since: earlier.completedAt)["dumbbell_seated_lateral_raise"]?.last)
        XCTAssertEqual(partial.sets.count, 3)
        XCTAssertEqual(partial.change(from: comparison.earlier), .differentSets)
    }

    @MainActor
    func testProgressComparesHigherLoadAtTheSameRepsAndPreservesTheStrengthEstimate() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        var earlier = makeCompletedWorkout(completedAt: now.addingTimeInterval(-172_800))
        earlier.sets[0].weight = 140
        earlier.sets[0].recordedUnit = .kilograms
        var latest = makeCompletedWorkout(completedAt: now)
        latest.sets[0].weight = 145
        latest.sets[0].recordedUnit = .kilograms
        latest.sets[0].rpe = 9
        repository.completedWorkouts = [earlier, latest]
        let store = TrainingProgressStore(repository: repository)
        let history = store.exercisePerformances(since: earlier.completedAt)["barbell_bench_press"]
        let comparison = try XCTUnwrap(history?.periodComparison)

        XCTAssertEqual(comparison.latest.change(from: comparison.earlier), .higherLoad(sameReps: true))
        XCTAssertEqual(comparison.latest.effortComparison(with: comparison.earlier), "Similar recorded RPE")
        XCTAssertEqual(comparison.latest.estimatedOneRepMaxKilograms, RankingCalculator.epleyOneRepMax(weight: 145, repetitions: 5))

        latest.exercises[0].machineLoadType = .plateLoaded
        repository.completedWorkouts = [earlier, latest]
        let differentSetup = try XCTUnwrap(store.exercisePerformances(since: earlier.completedAt)["barbell_bench_press"]?.last)
        XCTAssertEqual(differentSetup.change(from: comparison.earlier), .differentSets)
        XCTAssertFalse(differentSetup.matchesPrescription(of: comparison.earlier))
    }

    func testExerciseProgressPointsExcludeTimedExercises() {
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.exercises[0].trackingType = "Weight + Time"
        XCTAssertTrue(
            WorkoutProgressPresentation.progressPoints(
                from: [workout],
                exerciseID: workout.exercises[0].exerciseID,
                preferredUnit: .pounds
            ).isEmpty
        )
    }

    func testWorkoutPRDetectorExcludesTimedSnapshots() {
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.exercises[0].trackingType = "Weight + Time"
        XCTAssertTrue(
            WorkoutPRDetector.candidates(
                workoutID: workout.id,
                exercises: workout.exercises,
                sets: workout.sets,
                existingLifts: [],
                completedWorkouts: [],
                excludingCompletedWorkoutID: workout.id
            ).isEmpty
        )
    }

    @MainActor
    func testTrainingProgressDoesNotCountWarmupOnlyExerciseAsComplete() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = UUID()
        let phaseID = UUID()
        let weekID = UUID()
        let sessionID = UUID()
        let prescriptionID = UUID()
        repository.workoutWeeks = [WorkoutWeek(
            id: weekID, planID: planID, phaseID: phaseID, weekNumber: 1, title: "Week 1", notes: ""
        )]
        repository.workoutSessions = [WorkoutSession(
            id: sessionID, weekID: weekID, day: "Monday", name: "Upper", order: 0, notes: ""
        )]
        repository.workoutPrescriptions = [WorkoutExercisePrescription(
            id: prescriptionID, sessionID: sessionID, exerciseID: "bench", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 1, reps: "5", restSeconds: 120, order: 0, notes: ""
        )]
        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: prescriptionID, performedAt: .now, setNumber: 1,
            weight: 45, reps: 10, rpe: nil, isWarmup: true, isComplete: true
        )]
        let store = TrainingProgressStore(repository: repository)

        XCTAssertEqual(store.completedPrescriptionCount(for: repository.workoutSessions[0]), 0)
        XCTAssertEqual(store.weekCompletion(for: repository.workoutWeeks[0]), 0)
    }

    @MainActor
    func testRepeatedWeekCompletionPreparationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = UUID()
        let phaseID = UUID()
        let week = WorkoutWeek(
            id: UUID(), planID: planID, phaseID: phaseID, weekNumber: 1, title: "Week 1", notes: ""
        )
        repository.workoutWeeks = [week]
        let sessions = (0..<40).map { index in
            WorkoutSession(
                id: UUID(), weekID: week.id, day: "Monday", name: "Session \(index)", order: index, notes: ""
            )
        }
        repository.workoutSessions = sessions
        let prescriptions = (0..<400).map { index in
            WorkoutExercisePrescription(
                id: UUID(),
                sessionID: sessions[index / 10].id,
                exerciseID: "exercise-\(index)",
                exerciseName: "Exercise \(index)",
                bodyPart: "Chest",
                equipment: "Barbell",
                sets: 1,
                reps: "8",
                restSeconds: 120,
                order: index % 10,
                notes: ""
            )
        }
        repository.workoutPrescriptions = prescriptions
        repository.workoutSetLogs = (0..<5_000).map { index in
            WorkoutSetLog(
                id: UUID(),
                prescriptionID: prescriptions[index % prescriptions.count].id,
                performedAt: .now,
                setNumber: index / prescriptions.count % 3 + 1,
                weight: 100,
                reps: 8,
                rpe: nil,
                isWarmup: false,
                isComplete: index % prescriptions.count < 200
            )
        }
        let store = TrainingProgressStore(repository: repository)
        XCTAssertEqual(store.weekCompletion(for: week), 0.5, accuracy: 0.0001)

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<50 {
                _ = store.weekCompletion(for: week)
            }
        }
    }

    @MainActor
    func testWeekCompletionInvalidatesWhenSetLogsChange() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = UUID()
        let phaseID = UUID()
        let week = WorkoutWeek(
            id: UUID(), planID: planID, phaseID: phaseID, weekNumber: 1, title: "Week 1", notes: ""
        )
        let session = WorkoutSession(
            id: UUID(), weekID: week.id, day: "Monday", name: "Session", order: 0, notes: ""
        )
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "bench", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 1, reps: "5", restSeconds: 120, order: 0, notes: ""
        )
        repository.workoutWeeks = [week]
        repository.workoutSessions = [session]
        repository.workoutPrescriptions = [prescription]
        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: prescription.id, performedAt: .now, setNumber: 1,
            weight: 100, reps: 5, rpe: nil, isWarmup: false, isComplete: false
        )]
        let store = TrainingProgressStore(repository: repository)

        XCTAssertEqual(store.weekCompletion(for: week), 0)
        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: prescription.id, performedAt: .now, setNumber: 1,
            weight: 100, reps: 5, rpe: nil, isWarmup: false, isComplete: true
        )]
        XCTAssertEqual(store.weekCompletion(for: week), 1)
    }

    @MainActor
    func testWeekCompletionCountsFinishedPlannedWorkoutHistory() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = UUID()
        let phaseID = UUID()
        let week = WorkoutWeek(
            id: UUID(), planID: planID, phaseID: phaseID, weekNumber: 1, title: "Week 1", notes: ""
        )
        let session = WorkoutSession(
            id: UUID(), weekID: week.id, day: "Monday", name: "Session", order: 0, notes: ""
        )
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "bench", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 1, reps: "5", restSeconds: 120, order: 0, notes: ""
        )
        repository.workoutWeeks = [week]
        repository.workoutSessions = [session]
        repository.workoutPrescriptions = [prescription]
        let store = TrainingProgressStore(repository: repository)

        XCTAssertEqual(store.weekCompletion(for: week), 0)
        XCTAssertEqual(store.completedPrescriptionCount(for: session), 0)

        let workoutID = UUID()
        let exerciseID = UUID()
        let exercise = WorkoutExerciseSnapshot(
            id: exerciseID,
            sourcePrescriptionID: prescription.id,
            exerciseID: "bench",
            exerciseName: "Bench",
            bodyPart: "Chest",
            equipment: "Barbell",
            targetSets: 1,
            targetReps: "5",
            restSeconds: 120,
            order: 0,
            notes: ""
        )
        let completedSet = WorkoutSetLog(
            id: UUID(), prescriptionID: exerciseID, performedAt: .now, setNumber: 1,
            weight: 100, reps: 5, rpe: nil, isWarmup: false, isComplete: true, workoutID: workoutID
        )
        repository.completedWorkouts = [CompletedWorkout(
            id: workoutID,
            source: .planned,
            sourceSessionID: session.id,
            sourcePlanID: planID,
            name: session.name,
            dayLabel: session.day,
            startedAt: .now,
            completedAt: .now,
            duration: 1_800,
            effort: 3,
            notes: "",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [exercise],
            sets: [completedSet],
            linkedSubmissionIDs: []
        )]

        XCTAssertEqual(store.weekCompletion(for: week), 1)
        XCTAssertEqual(store.completedPrescriptionCount(for: session), 1)
    }

    @MainActor
    func testRepeatedProgressExerciseOptionsPreparationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = (0..<5_000).map { index in
            makeCompletedWorkout(completedAt: Date(timeIntervalSince1970: 1_900_000_000 + Double(index)))
        }
        let store = TrainingProgressStore(repository: repository)
        let bench = MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" }!
        let catalog = Array(repeating: bench, count: 5_000)
        XCTAssertEqual(
            store.progressExerciseOptions(catalog: catalog, customTrainingExercisesRevision: 0).count,
            5_000
        )

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<50 {
                _ = store.progressExerciseOptions(catalog: catalog, customTrainingExercisesRevision: 0)
            }
        }
    }

    @MainActor
    func testProgressExerciseOptionsIncludesEntireStrengthCatalogRegardlessOfWorkoutHistory() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let firstWorkout = makeCompletedWorkout(completedAt: .now)
        repository.completedWorkouts = [firstWorkout]
        let alternateExerciseID = MockData.trainingExerciseLibrary.dropFirst().first!.id
        var secondWorkout = makeCompletedWorkout(completedAt: .now)
        secondWorkout.exercises[0].exerciseID = alternateExerciseID
        let store = TrainingProgressStore(repository: repository)
        let catalog = MockData.trainingExerciseLibrary
        let expectedIDs = catalog
            .filter { ExerciseTrackingKind($0.trackingType) == .weightReps }
            .sorted { $0.name < $1.name }
            .map(\.id)

        XCTAssertEqual(
            store.progressExerciseOptions(catalog: catalog, customTrainingExercisesRevision: 0).map(\.id),
            expectedIDs
        )
        repository.completedWorkouts.append(secondWorkout)
        XCTAssertEqual(
            store.progressExerciseOptions(catalog: catalog, customTrainingExercisesRevision: 0).map(\.id),
            expectedIDs
        )
    }

    @MainActor
    func testRepeatedPreviousComparableWorkoutPreparationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = (0..<5_000).map { index in
            var workout = makeCompletedWorkout(completedAt: Date(timeIntervalSince1970: 1_900_000_000 + Double(index)))
            workout.name = "Workout \(index)"
            workout.sourceSessionID = UUID()
            return workout
        }
        let store = TrainingProgressStore(repository: repository)
        let missingSessionID = UUID()
        XCTAssertNil(store.previousComparableWorkout(sessionID: missingSessionID, workoutName: "Missing workout"))

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<50 {
                _ = store.previousComparableWorkout(sessionID: missingSessionID, workoutName: "Missing workout")
            }
        }
    }

    @MainActor
    func testPreviousComparableWorkoutInvalidatesWhenWorkoutHistoryChanges() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let sessionID = UUID()
        let store = TrainingProgressStore(repository: repository)

        XCTAssertNil(store.previousComparableWorkout(sessionID: sessionID, workoutName: "Upper body"))
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.name = "Upper body"
        workout.sourceSessionID = sessionID
        repository.completedWorkouts = [workout]
        XCTAssertEqual(
            store.previousComparableWorkout(sessionID: sessionID, workoutName: "Upper body")?.id,
            workout.id
        )
    }

    @MainActor
    func testRepeatedHomeWeeklySummaryPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let week = WorkoutWeek(
            id: UUID(), planID: UUID(), phaseID: UUID(), weekNumber: 1, title: "Week 1", notes: ""
        )
        repository.workoutWeeks = [week]
        repository.workoutSessions = (0..<25_000).map { index in
            WorkoutSession(
                id: UUID(),
                weekID: index < 4 ? week.id : UUID(),
                day: "Monday",
                name: "Session \(index)",
                order: index,
                notes: ""
            )
        }
        let store = TrainingProgressStore(repository: repository)
        let referenceDate = Date(timeIntervalSince1970: 1_900_300_000)
        _ = store.homeWeeklySummary(
            referenceDate: referenceDate,
            currentWeek: week,
            preferredUnit: .pounds
        )
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<50 {
                _ = store.homeWeeklySummary(
                    referenceDate: referenceDate,
                    currentWeek: week,
                    preferredUnit: .pounds
                )
            }
        }
    }

    @MainActor
    func testHomeWeeklySummaryInvalidatesWhenSessionsChange() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let week = WorkoutWeek(
            id: UUID(), planID: UUID(), phaseID: UUID(), weekNumber: 1, title: "Week 1", notes: ""
        )
        repository.workoutWeeks = [week]
        repository.workoutSessions = [WorkoutSession(
            id: UUID(), weekID: week.id, day: "Monday", name: "Session 1", order: 0, notes: ""
        )]
        let store = TrainingProgressStore(repository: repository)
        let referenceDate = Date(timeIntervalSince1970: 1_900_300_000)

        XCTAssertEqual(store.homeWeeklySummary(
            referenceDate: referenceDate,
            currentWeek: week,
            preferredUnit: .pounds
        ).plannedWorkoutCount, 1)

        repository.workoutSessions.append(WorkoutSession(
            id: UUID(), weekID: week.id, day: "Tuesday", name: "Session 2", order: 1, notes: ""
        ))

        XCTAssertEqual(store.homeWeeklySummary(
            referenceDate: referenceDate,
            currentWeek: week,
            preferredUnit: .pounds
        ).plannedWorkoutCount, 2)
    }

    @MainActor
    func testHomeWeeklyTrainingDaysCountEachDateOnce() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let weekStart = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start)
        let secondDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: weekStart))
        repository.completedWorkouts = [
            makeCompletedWorkout(completedAt: weekStart.addingTimeInterval(3_600)),
            makeCompletedWorkout(completedAt: weekStart.addingTimeInterval(7_200)),
            makeCompletedWorkout(completedAt: secondDay.addingTimeInterval(3_600))
        ]

        let summary = TrainingProgressStore(repository: repository).homeWeeklySummary(
            referenceDate: weekStart,
            currentWeek: nil,
            preferredUnit: .pounds
        )

        XCTAssertEqual(summary.completedWorkoutCount, 3)
        XCTAssertEqual(summary.completedTrainingDayCount, 2)
    }

    func testSeasonUsesServerUTCBoundariesAndSkipsTiedRivals() throws {
        let viewer = UUID()
        let other = UUID()
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        let end = start.addingTimeInterval(31 * 86400)
        let rows: [RivalSeasonDTO.Row] = [
            .init(track: .improvement, athlete_id: viewer, name: "You", rank: 3, score: 11, movement: "back_squat"),
            .init(track: .improvement, athlete_id: UUID(), name: "First", rank: 1, score: 17, movement: "back_squat"),
            .init(track: .improvement, athlete_id: other, name: "Next", rank: 2, score: 12, movement: "back_squat"),
            .init(track: .improvement, athlete_id: UUID(), name: "Tied", rank: 3, score: 11, movement: "back_squat")
        ]
        let dto = RivalSeasonDTO(viewer_id: viewer, starts_at: start, ends_at: end, as_of: end.addingTimeInterval(-1), standings: rows)
        let season = try dto.season(for: viewer)
        XCTAssertEqual(season.daysRemaining, 1)
        XCTAssertEqual(season.nextRival(for: viewer, track: .improvement)?.id, other)
        XCTAssertNil(season.nextRival(for: viewer, track: .consistency))
        XCTAssertThrowsError(try dto.season(for: UUID()))
        XCTAssertThrowsError(try RivalSeasonDTO(viewer_id: viewer, starts_at: start, ends_at: end, as_of: end, standings: rows).season(for: viewer))
        XCTAssertThrowsError(try RivalSeasonDTO(viewer_id: viewer, starts_at: start, ends_at: end, as_of: start, standings: rows + rows).season(for: viewer))
    }

    @MainActor
    func testTrainingWindowUsesCalendarWeeksAndDistinctDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let monday = Date(timeIntervalSince1970: 1_736_121_600)
        let sunday = monday.addingTimeInterval(-86_400)
        let prior = makeExerciseHistoryWorkout(completedAt: sunday.addingTimeInterval(-1), unit: .kilograms, sets: [(50, 2, false, true)])
        let first = makeExerciseHistoryWorkout(completedAt: sunday, unit: .kilograms, sets: [(40, 10, false, true), (10, 4, true, true)])
        let second = makeExerciseHistoryWorkout(completedAt: monday, unit: .pounds, sets: [(100, 5, false, true)])
        let third = makeExerciseHistoryWorkout(completedAt: monday.addingTimeInterval(1), unit: .kilograms, sets: [(60, 2, false, true), (99, 3, false, false)])
        let future = makeExerciseHistoryWorkout(completedAt: monday.addingTimeInterval(5), unit: .kilograms, sets: [(200, 5, false, true)])
        let window = TrainingWindow(from: sunday, through: future.completedAt, workouts: [future, second, first, third, prior],
                                    catalog: [], calendar: calendar, now: third.completedAt)
        XCTAssertEqual(window.days, 2)
        XCTAssertEqual(window.weeks.map(\.sessions), [1, 2])
        XCTAssertEqual(window.weeks.map(\.partial), [true, true])
        XCTAssertEqual(window.trainingDays, 2)
        XCTAssertEqual(window.previousSessions, 1)
        XCTAssertEqual(window.sets, 3)
        XCTAssertEqual(window.volume, 520 + RankingCalculator.poundsToKilograms(500), accuracy: 0.01)
        XCTAssertEqual(window.direct["Chest"], 3)
        XCTAssertEqual(window.previousDirect["Chest"], 1)
    }

    @MainActor
    func testReviewRetainsEarlierBenchmarksAndTierTrendUsesDailyBest() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let start = Calendar.current.startOfDay(for: .now)
        let before = makeExerciseHistoryWorkout(completedAt: start.addingTimeInterval(-60), unit: .kilograms, sets: [(110, 1, false, true)])
        let first = makeExerciseHistoryWorkout(completedAt: start, unit: .kilograms, sets: [(90, 1, false, true), (300, 1, true, true)])
        let second = makeExerciseHistoryWorkout(completedAt: start.addingTimeInterval(60), unit: .pounds, sets: [(220, 1, false, true)])
        let end = makeExerciseHistoryWorkout(completedAt: start.addingTimeInterval(120), unit: .kilograms, sets: [(120, 1, false, true)])
        repository.completedWorkouts = [end, first, second, before]
        let period = DateInterval(start: start, end: end.completedAt)
        XCTAssertEqual(WorkoutPRDetector.completedRecordCount(workouts: repository.completedWorkouts, existingLifts: [], countingIn: period), 0)
        let points = TrainingProgressStore(repository: repository).tierHistory(days: 1, submissions: [], through: second.completedAt)
        let bench = try XCTUnwrap(points["bench"])
        XCTAssertEqual(bench.count, 1)
        XCTAssertEqual(bench[0].kg, RankingCalculator.poundsToKilograms(220), accuracy: 0.01)
    }

    @MainActor
    func testTrainingRecapUsesHalfOpenWeeksAndCompletedWorkingSetsInKilograms() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let calendar = Calendar.current
        let week = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now))
        let interval = DateInterval(start: week.start, end: week.end)
        var atStart = makeExerciseHistoryWorkout(
            completedAt: week.start, unit: .kilograms,
            sets: [(100, 5, false, true), (200, 3, true, true), (150, 5, false, false)]
        )
        atStart.duration = 120
        var sameDay = makeExerciseHistoryWorkout(
            completedAt: week.start.addingTimeInterval(4 * 3_600), unit: .pounds,
            sets: [(220.462262, 2, false, true)]
        )
        sameDay.duration = 240
        var nextDay = makeExerciseHistoryWorkout(
            completedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: week.start)), unit: .kilograms,
            sets: [(60, 1, false, true)]
        )
        nextDay.duration = 360
        let empty = makeExerciseHistoryWorkout(
            completedAt: week.start.addingTimeInterval(5 * 3_600), unit: .kilograms, sets: []
        )
        let atEnd = makeExerciseHistoryWorkout(completedAt: week.end, unit: .kilograms, sets: [(500, 1, false, true)])
        repository.completedWorkouts = [atStart, sameDay, nextDay, empty, atEnd]
        let store = TrainingProgressStore(repository: repository)

        let recap = store.trainingRecap(in: interval)

        XCTAssertEqual(recap.workoutCount, 3)
        XCTAssertEqual(recap.trainingDayCount, 2)
        XCTAssertEqual(recap.workingSetCount, 3)
        XCTAssertEqual(recap.duration, 720)
        XCTAssertEqual(recap.averageWorkoutDuration, 240)
        XCTAssertEqual(recap.averageSetsPerWorkout, 1)
        XCTAssertEqual(recap.exerciseCount, 1)
        XCTAssertEqual(recap.exerciseSetCounts[atStart.exercises[0].exerciseName], 3)
        XCTAssertEqual(recap.volumeKilograms, 760, accuracy: 0.02)
        for unit in [UnitSystem.kilograms, .pounds] {
            let weekly = store.homeWeeklySummary(referenceDate: week.start, currentWeek: nil, preferredUnit: unit)
            XCTAssertEqual(weekly.points.count, 7)
            for (day, kg) in zip(weekly.points, [700.0, 60, 0, 0, 0, 0, 0]) {
                XCTAssertEqual(day.volume, MeasurementFormatting.displayWeight(kg, unit: unit), accuracy: 0.05)
            }
            XCTAssertEqual(weekly.volume, MeasurementFormatting.displayWeight(recap.volumeKilograms, unit: unit), accuracy: 0.05)
        }

        repository.completedWorkouts = []
        let emptyRecap = store.trainingRecap(in: interval)
        XCTAssertEqual(emptyRecap.averageWorkoutDuration, 0)
        XCTAssertEqual(emptyRecap.averageSetsPerWorkout, 0)
        XCTAssertEqual(emptyRecap, TrainingRecapSummary(workoutCount: 0, trainingDayCount: 0, workingSetCount: 0, duration: 0, volumeKilograms: 0))
    }

    @MainActor
    func testWorkoutHistoryCSVQuotesAndNeutralizesCellsAndSeparatesUnitsAndDurations() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var weights = makeExerciseHistoryWorkout(
            completedAt: Date(timeIntervalSince1970: 1_900_000_000), unit: .kilograms,
            sets: [(220.462262, 5, false, true), (100, 3, true, true), (90, 2, false, false)]
        )
        weights.name = "Bench Session"
        weights.exercises[0].exerciseName = "Bench, \"Press\""
        weights.sets[0].recordedUnit = .pounds

        var timed = makeExerciseHistoryWorkout(
            completedAt: Date(timeIntervalSince1970: 1_900_000_100), unit: .kilograms,
            sets: [(999, 45, false, true)]
        )
        timed.name = "Timed Session"
        timed.duration = 1_234
        timed.exercises[0].trackingType = "Time"
        timed.sets[0].rpe = nil

        var emptyWorkout = makeExerciseHistoryWorkout(
            completedAt: Date(timeIntervalSince1970: 1_900_000_200), unit: .kilograms, sets: []
        )
        emptyWorkout.name = "=CSV, \"safe\"\nΩ"
        emptyWorkout.duration = 567
        repository.completedWorkouts = [weights, timed, emptyWorkout]

        let csv = TrainingProgressStore(repository: repository).workoutHistoryCSV()

        XCTAssertTrue(csv.hasPrefix("\"workout_id\",\"workout_name\",\"started_at_utc\""))
        XCTAssertTrue(csv.hasSuffix("\r\n"))
        XCTAssertEqual(String(data: Data(csv.utf8), encoding: .utf8), csv)
        XCTAssertTrue(csv.contains("\"Bench, \"\"Press\"\"\""))
        XCTAssertTrue(csv.contains("\"1\",\"false\",\"true\",\"220.462262\",\"lb\",\"\(MeasurementFormatting.normalizeToKilograms(220.462262, unit: .pounds))\",\"5\",\"\",\"8\""))
        XCTAssertTrue(csv.contains("\"2\",\"true\",\"true\""))
        XCTAssertTrue(csv.contains("\"3\",\"false\",\"false\""))
        XCTAssertTrue(csv.contains("\"Time\",\"1\",\"false\",\"true\",\"999.0\",\"kg\",\"999.0\",\"\",\"45\",\"\""))
        XCTAssertTrue(csv.contains("\"'=CSV, \"\"safe\"\"\nΩ\""))
        XCTAssertTrue(csv.contains("\"567.0\",\"\",\"\",\"\",\"\""))

        repository.completedWorkouts = []
        let headerOnly = TrainingProgressStore(repository: repository).workoutHistoryCSV()
        XCTAssertEqual(headerOnly.components(separatedBy: "\r\n").count, 2)
        XCTAssertTrue(headerOnly.hasSuffix("\r\n"))
    }

    @MainActor
    func testEmptyProgressAnalyticsKeepCalendarAndWeeklyAxesVisible() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        let weekStart = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start)
        let store = TrainingProgressStore(repository: repository)

        let weekly = store.homeWeeklySummary(
            referenceDate: weekStart,
            currentWeek: nil,
            preferredUnit: .pounds
        )
        XCTAssertEqual(weekly.points.count, 7)
        XCTAssertEqual(weekly.completedWorkoutCount, 0)
        XCTAssertEqual(weekly.completedSetCount, 0)
        XCTAssertEqual(weekly.volume, 0)

        let muscleWeeks = store.weeklyWorkingSetsByMuscle(referenceDate: weekStart, weekCount: 4)
        XCTAssertEqual(muscleWeeks.count, 4)
        XCTAssertTrue(muscleWeeks.allSatisfy { $0.counts.isEmpty })
    }

    func testPopularCatalogDoesNotUseDumbbellAsUnresolvedFallback() {
        let expansion = PopularExerciseCatalog.exercises
        XCTAssertTrue(
            PopularExerciseCatalog.exercises.allSatisfy { $0.symbolName != "dumbbell.fill" },
            "Expanded catalog entries should use movement-aware or neutral symbols"
        )
        XCTAssertTrue(
            PopularExerciseCatalog.exercises.allSatisfy { $0.symbolName != "figure.strengthtraining.traditional" },
            "Expanded catalog entries should not fall back to the generic traditional lifting figure"
        )
        let symbolsByID = Dictionary(uniqueKeysWithValues: PopularExerciseCatalog.exercises.map { ($0.id, $0.symbolName) })
        XCTAssertEqual(symbolsByID["machine_wide_grip_pulldown"], "figure.climbing")
        XCTAssertEqual(symbolsByID["cable_standing_row"], "figure.rower")
        let weakSymbols = Set(["arrow.up", "arrow.down", "arrow.left.and.right", "arrow.up.and.down"])
        XCTAssertTrue(expansion.allSatisfy { !weakSymbols.contains($0.symbolName) })
    }

    @MainActor
    func testNameOnlyExerciseIconRendersNeutralFallback() {
        let renderer = ImageRenderer(
            content: ExerciseNameIcon(name: "Unresolved historical lift", fallbackSymbol: "dumbbell.fill")
        )
        renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
        XCTAssertNotNil(renderer.uiImage)
    }

    func testWorkoutPreferencesDecodeRemovedGoalAndMissingOptionalDefaults() throws {
        let legacyPreferences = Data(
            #"{"automaticallySubmitVideoBackedPRs":false,"didExplainAutomaticPRs":false,"defaultRestTimerEnabled":true,"weeklyTrainingDayGoal":3}"#.utf8
        )

        let preferences = try JSONDecoder().decode(WorkoutPreferences.self, from: legacyPreferences)

        XCTAssertTrue(preferences.defaultRestTimerEnabled)
        XCTAssertNil(preferences.adaptiveRestTimerEnabled)
        XCTAssertNil(preferences.missedWorkoutRemindersEnabled)
        XCTAssertNil(preferences.workoutDayRemindersEnabled)
    }

    func testAdaptiveRestSecondsFollowLoggedEffortAndRespectMinimum() {
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 9), 90)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 10), 90)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 1), 45)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 6), 45)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 45, rpe: 1), 30)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 20, rpe: 1), 20)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 7), 60)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 8), 60)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: nil), 60)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 0), 60)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 60, rpe: 11), 60)
        XCTAssertEqual(WorkoutAdaptiveProgression.restSeconds(base: 0, rpe: 10), 0)
    }

    @MainActor
    func testHomeWeeklyVolumeExcludesTimeTrackedSets() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.customTrainingExercises = [TrainingExerciseCatalogItem(
            id: "timed_plank_test",
            name: "Timed Plank Test",
            bodyPart: "Core",
            workoutCategory: "Core",
            defaultSets: 1,
            defaultReps: "30 sec",
            symbolName: "figure.core.training",
            trackingType: ExerciseTrackingKind.time.rawValue
        )]

        var workout = makeCompletedWorkout(completedAt: .now)
        let mixedUnitExerciseID = UUID()
        workout.exercises.append(WorkoutExerciseSnapshot(
            id: mixedUnitExerciseID,
            sourcePrescriptionID: nil,
            exerciseID: "back_squat",
            exerciseName: "Back Squat",
            bodyPart: "Quadriceps",
            equipment: "Barbell",
            targetSets: 1,
            targetReps: "5",
            restSeconds: 120,
            order: 1,
            notes: ""
        ))
        workout.sets.append(WorkoutSetLog(
            id: UUID(),
            prescriptionID: mixedUnitExerciseID,
            performedAt: workout.completedAt,
            setNumber: 1,
            weight: 100,
            reps: 5,
            rpe: nil,
            isWarmup: false,
            isComplete: true,
            workoutID: workout.id,
            recordedUnit: .kilograms
        ))
        let timedExerciseID = UUID()
        workout.exercises.append(WorkoutExerciseSnapshot(
            id: timedExerciseID,
            sourcePrescriptionID: nil,
            exerciseID: "timed_plank_test",
            exerciseName: "Timed Plank Test",
            bodyPart: "Core",
            equipment: "Bodyweight",
            targetSets: 1,
            targetReps: "30 sec",
            restSeconds: 30,
            order: 2,
            notes: ""
        ))
        workout.sets.append(WorkoutSetLog(
            id: UUID(),
            prescriptionID: timedExerciseID,
            performedAt: workout.completedAt,
            setNumber: 1,
            weight: 500,
            reps: 30,
            rpe: nil,
            isWarmup: false,
            isComplete: true,
            workoutID: workout.id,
            recordedUnit: .pounds
        ))
        repository.completedWorkouts = [workout]

        let store = TrainingProgressStore(repository: repository)
        let catalog = repository.trainingExerciseCatalog
        let expectedPounds = 1_125 + MeasurementFormatting.convert(500, from: .kilograms, to: .pounds)
        let expectedKilograms = MeasurementFormatting.convert(1_125, from: .pounds, to: .kilograms) + 500
        XCTAssertEqual(workout.totalVolume(in: .pounds, catalog: catalog), expectedPounds, accuracy: 0.001)
        XCTAssertEqual(workout.totalVolume(in: .kilograms, catalog: catalog), expectedKilograms, accuracy: 0.001)
        let summary = store.homeWeeklySummary(
            referenceDate: workout.completedAt,
            currentWeek: nil,
            preferredUnit: .pounds
        )

        XCTAssertEqual(summary.completedSetCount, 3)
        XCTAssertEqual(summary.volume, expectedPounds, accuracy: 0.001)
        let dayStart = Calendar.current.startOfDay(for: workout.completedAt)
        let dayEnd = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: dayStart))
        let recap = store.trainingRecap(in: DateInterval(start: dayStart, end: dayEnd))
        XCTAssertEqual(recap.workingSetCount, 3)
        XCTAssertEqual(
            recap.volumeKilograms,
            expectedKilograms,
            accuracy: 0.001
        )
        XCTAssertEqual(workout.totalVolume(in: .kilograms, catalog: catalog), recap.volumeKilograms, accuracy: 0.001)
    }

    @MainActor
    func testTrainingProgressStrengthTierCacheInvalidatesForAdditionalPerformances() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        repository.currentProfile.bodyweightPounds = RankingCalculator.kilogramsToPounds(100)
        repository.currentProfile.sexCategory = .male
        let store = TrainingProgressStore(repository: repository)
        let initialPerformances = [
            StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 75),
            StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 50),
            StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 100)
        ]
        let improvedPerformances = [
            StrengthLiftPerformance(exerciseID: "squat", estimatedOneRepMaxKilograms: 200),
            StrengthLiftPerformance(exerciseID: "bench", estimatedOneRepMaxKilograms: 150),
            StrengthLiftPerformance(exerciseID: "deadlift", estimatedOneRepMaxKilograms: 250)
        ]

        let initial = store.strengthTierSummary(including: initialPerformances)
        XCTAssertEqual(store.strengthTierSummary(including: initialPerformances), initial)

        let improved = store.strengthTierSummary(including: improvedPerformances)
        XCTAssertGreaterThan(improved.overallTier, initial.overallTier)
    }

    @MainActor
    func testAppStrengthTierCacheInvalidatesWhenSubmittedLiftsChange() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        repository.currentProfile.bodyweightPounds = RankingCalculator.kilogramsToPounds(100)
        repository.currentProfile.sexCategory = .male
        repository.lifts = [
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(75), exerciseID: "squat"),
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(50), exerciseID: "bench"),
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(100), exerciseID: "deadlift")
        ]
        let appState = AppState(repository: repository)

        let initial = appState.strengthTierSummary
        XCTAssertEqual(appState.strengthTierSummary, initial)

        repository.lifts = [
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(200), exerciseID: "squat"),
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(150), exerciseID: "bench"),
            makeLift(userID: repository.currentProfile.id, weight: RankingCalculator.kilogramsToPounds(250), exerciseID: "deadlift")
        ]

        XCTAssertGreaterThan(appState.strengthTierSummary.overallTier, initial.overallTier)
    }

    func testLeaderboardOrdering() {
        let profiles = (0..<6).map { makeProfile(username: "lifter_\($0)") }
        let lifts = profiles.enumerated().map { index, profile in
            makeLift(userID: profile.id, weight: 500 - Double(index * 10))
        }
        let entries = RankingCalculator.leaderboardEntries(
            profiles: profiles,
            lifts: lifts,
            rankingType: .absolute,
            verifiedOnly: true,
            currentUserID: profiles[0].id
        )
        XCTAssertGreaterThan(entries.count, 5)
        XCTAssertTrue(entries[0].score >= entries[1].score)
        XCTAssertTrue(entries.contains { $0.profile.id == profiles[0].id })
    }

    @MainActor
    func testRepeatedLeaderboardReadPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let profiles = (0..<5_000).map { makeProfile(username: "performance_lifter_\($0)") }
        repository.profiles = profiles
        repository.currentProfile = profiles[0]
        repository.lifts = profiles.enumerated().map { index, profile in
            makeLift(userID: profile.id, weight: 700 - Double(index % 300))
        }
        let appState = AppState(repository: repository)
        appState.verifiedOnly = false
        appState.leaderboardFilters = LeaderboardFilters(exerciseID: "deadlift")
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for millisecond in 0..<50 {
                _ = appState.leaderboardEntries(
                    referenceDate: referenceDate.addingTimeInterval(Double(millisecond) / 1_000)
                )
            }
        }
    }

    @MainActor
    func testLeaderboardSearchMatchesWithoutRebuildingSearchFields() {
        var cafeProfile = makeProfile(username: "CaseyLifter")
        cafeProfile.displayName = "Café Athlete"
        let profiles = [cafeProfile, makeProfile(username: "other_lifter")]
        let entries = RankingCalculator.leaderboardEntries(
            profiles: profiles,
            lifts: profiles.map { makeLift(userID: $0.id, weight: 500) },
            rankingType: .absolute,
            verifiedOnly: true,
            currentUserID: profiles[0].id
        )
        let view = LeaderboardsView()

        XCTAssertEqual(view.visibleEntries(from: entries, query: "cafe").map(\.profile.id), [])
        XCTAssertEqual(view.visibleEntries(from: entries, query: "CASEY").map(\.profile.id), [profiles[0].id])
    }

    func testRepeatedLeaderboardOptionSearchPerformance() {
        let options = (0..<5_000).map { index in
            LeaderboardOption(
                id: "gym_\(index)",
                title: "Performance Gym \(index)",
                subtitle: "Miami, Florida • Location \(index)"
            )
        }
        let measureOptions = XCTMeasureOptions()
        measureOptions.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: measureOptions) {
            for _ in 0..<20 {
                _ = LeaderboardOptionSearch.filter(options, query: "performance miami")
            }
        }
    }

    func testLeaderboardOptionSearchPreservesMultiTokenAndAccentMatching() {
        let options = [
            LeaderboardOption(id: "cafe", title: "Café Élite", subtitle: "São Paulo"),
            LeaderboardOption(id: "other", title: "Downtown Strength", subtitle: "Miami")
        ]

        XCTAssertEqual(
            LeaderboardOptionSearch.filter(options, query: "cafe sao").map(\.id),
            ["cafe"]
        )
    }

    @MainActor
    func testLeaderboardUpdatesImmediately() {
        let repository = DemoRepository()
        repository.profiles = [repository.currentProfile]
        let store = CompetitionStore(repository: repository)
        store.verifiedOnly = false
        store.filters = LeaderboardFilters(exerciseID: "deadlift")
        store.filters.rankingType = .absolute

        let referenceDate = Date(timeIntervalSince1970: 1_782_374_400)
        let snapshotDate = store.leaderboardSnapshotDate(referenceDate: referenceDate)
        var pendingLift = makeLift(userID: repository.currentProfile.id, weight: 2_000)
        pendingLift.createdAt = snapshotDate.addingTimeInterval(60)
        pendingLift.performedAt = pendingLift.createdAt
        pendingLift.leaderboardEligibleAt = referenceDate
        repository.lifts.append(pendingLift)

        let currentSnapshot = store.leaderboardEntries(referenceDate: referenceDate)
        XCTAssertTrue(currentSnapshot.contains { $0.lift.id == pendingLift.id })
        XCTAssertEqual(currentSnapshot.first?.lift.id, pendingLift.id)
    }

    @MainActor
    func testLocalVerifiedLeaderboardExcludesSelfReportedLifts() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let profile = makeProfile()
        let selfReportedProfile = makeProfile()
        repository.profiles = [profile, selfReportedProfile]
        repository.currentProfile = profile
        var verified = makeLift(userID: profile.id, weight: 405, hasVideo: true)
        verified.evidenceStatus = .videoBacked
        var selfReported = makeLift(userID: selfReportedProfile.id, weight: 315)
        selfReported.evidenceStatus = .selfReported
        selfReported.verificationStatus = .selfReported
        repository.lifts = [verified, selfReported]

        let store = CompetitionStore(repository: repository)
        store.filters = LeaderboardFilters(exerciseID: "deadlift", rankingType: .absolute)
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now).map(\.lift.id), [verified.id])

        store.verifiedOnly = false
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now).count, 2)

        store.filters.verificationLevel = .selfReported
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now).map(\.lift.id), [selfReported.id])
    }

    @MainActor
    func testLeaderboardCacheInvalidatesWhenProfilesChange() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var profile = makeProfile(username: "before_update")
        repository.profiles = [profile]
        repository.currentProfile = profile
        repository.lifts = [makeLift(userID: profile.id, weight: 500)]
        let appState = AppState(repository: repository)
        appState.verifiedOnly = false

        XCTAssertEqual(appState.leaderboardEntries().first?.profile.username, "before_update")

        profile.username = "after_update"
        repository.profiles[0] = profile

        XCTAssertEqual(appState.leaderboardEntries().first?.profile.username, "after_update")
    }

    @MainActor
    func testLeaderboardCacheTracksEligibilityWithinTheSameDay() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let profile = makeProfile(username: "eligibility_lifter")
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var eligibleLift = makeLift(userID: profile.id, weight: 400)
        eligibleLift.leaderboardEligibleAt = referenceDate
        var futureLift = makeLift(userID: profile.id, weight: 500)
        futureLift.leaderboardEligibleAt = referenceDate.addingTimeInterval(60)
        repository.profiles = [profile]
        repository.currentProfile = profile
        repository.lifts = [eligibleLift, futureLift]
        let appState = AppState(repository: repository)
        appState.verifiedOnly = false

        XCTAssertEqual(appState.leaderboardEntries(referenceDate: referenceDate).first?.lift.id, eligibleLift.id)
        XCTAssertEqual(
            appState.leaderboardEntries(referenceDate: referenceDate.addingTimeInterval(60)).first?.lift.id,
            futureLift.id
        )
    }

    @MainActor
    func testCompetitionStoreOwnsLeaderboardStateAndCanonicalSubmissionDrafts() throws {
        let repository = DemoRepository()
        let referenceDate = try XCTUnwrap(
            Calendar(identifier: .gregorian).date(from: DateComponents(
                timeZone: TimeZone(secondsFromGMT: 0),
                year: 2026,
                month: 7,
                day: 18,
                hour: 12
            ))
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let fixedID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let store = CompetitionStore(
            repository: repository,
            calendar: calendar,
            now: { referenceDate },
            makeID: { fixedID }
        )

        store.verifiedOnly = false
        store.selectLeaderboardExercise("deadlift")
        store.filters.repetitionCount = 1
        XCTAssertEqual(store.filters.rankingType, .absolute)
        XCTAssertTrue(store.leaderboardEntries(referenceDate: referenceDate).allSatisfy {
            $0.lift.exerciseID == "deadlift" && $0.lift.repetitions == 1
        })

        store.filters.weightClassID = "not-a-class"
        store.normalizeFilters()
        XCTAssertNil(store.filters.weightClassID)
        store.selectLeaderboardExercise(nil)
        XCTAssertEqual(store.filters.rankingType, .total)
        XCTAssertNil(store.filters.repetitionCount)

        let exercise = try XCTUnwrap(MockData.exercises.first { $0.id == "bench" })
        let gymID = UUID()
        repository.gyms = [Gym(
            id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas",
            memberCount: 0, verifiedLiftCount: 0
        )]
        repository.joinedGymIDs = [gymID]
        let submission = try XCTUnwrap(store.makeSubmission(
            exercise: exercise,
            weight: 100,
            unit: .kilograms,
            reps: 1,
            isActual: true,
            bodyweight: 200,
            date: referenceDate,
            gymID: gymID,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: nil,
            caption: "Test PR",
            requestVerification: true
        ))

        XCTAssertEqual(submission.id, fixedID)
        XCTAssertEqual(submission.userID, repository.currentProfile.id)
        XCTAssertEqual(submission.competitiveMovement, .barbellBenchPress)
        XCTAssertEqual(submission.exerciseID, CompetitiveMovement.barbellBenchPress.canonicalExerciseID)
        XCTAssertEqual(submission.normalizedWeightKilograms, 100, accuracy: 0.001)
        XCTAssertEqual(submission.estimatedOneRepMax, RankingCalculator.kilogramsToPounds(100), accuracy: 0.001)
        XCTAssertEqual(submission.evidenceStatus, .selfReported)
        XCTAssertEqual(submission.verificationStatus, .selfReported)
        XCTAssertEqual(submission.leaderboardEligibleAt, referenceDate)

        XCTAssertNil(store.makeSubmission(
            exercise: exercise,
            weight: 225,
            unit: .pounds,
            reps: 1,
            isActual: true,
            bodyweight: 200,
            date: referenceDate,
            gymID: UUID(),
            equipment: .raw,
            visibility: .publicLift,
            videoURL: nil,
            caption: "Invalid gym",
            requestVerification: false
        ))

        XCTAssertNotNil(store.makeSubmission(
            exercise: exercise,
            weight: 225,
            unit: .pounds,
            reps: 1,
            isActual: true,
            bodyweight: 200,
            date: referenceDate,
            gymID: nil,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: nil,
            caption: "No gym",
            requestVerification: false
        ))
    }

    @MainActor
    func testRemoteLeaderboardPreservesServerResultsRanksAndRefreshKeyTracksFilters() async {
        let repository = DemoRepository()
        var serverProfile = makeProfile(username: "server_ranked_lifter")
        serverProfile.experienceLevel = .beginner // public-card fallback; experience is not returned remotely
        serverProfile.countryCode = "US"
        serverProfile.city = "Miami"
        serverProfile.cityID = nil
        let serverLift = makeLift(userID: serverProfile.id, weight: 300, repetitions: 5)
        let serverEntry = LeaderboardEntry(rank: 2, profile: serverProfile, lift: serverLift, rankMovement: 0, score: 300, powerliftingBreakdown: nil)
        let service = StaticLeaderboardService(entries: [serverEntry])
        let store = CompetitionStore(repository: repository, leaderboardService: service)

        store.verifiedOnly = false
        await store.refreshLeaderboard()
        let unfilteredCount = store.leaderboardEntries(referenceDate: .now).count

        store.filters.repetitionCount = 5
        store.filters.experienceLevel = .advanced
        store.filters.verificationLevel = .videoVerified
        store.filters.country = "US"
        store.filters.city = "Miami"
        store.filters.cityID = UUID()
        await store.refreshLeaderboard()
        let filtered = store.leaderboardEntries(referenceDate: .now)

        XCTAssertEqual(unfilteredCount, 1)
        XCTAssertEqual(filtered.map(\.profile.id), [serverProfile.id])
        XCTAssertEqual(filtered.first?.lift.repetitions, 5)
        XCTAssertEqual(filtered.first?.profile.experienceLevel, .beginner)
        XCTAssertEqual(filtered.first?.lift.resolvedEvidenceStatus, .videoBacked)
        XCTAssertEqual(filtered.first?.rank, 2, "Client filtering must not replace the server's authoritative rank")

        let state = AppState()
        let initialKey = state.leaderboardRequestKey
        state.leaderboardFilters.repetitionCount = 5
        let repetitionKey = state.leaderboardRequestKey
        state.leaderboardFilters.experienceLevel = .advanced
        let experienceKey = state.leaderboardRequestKey
        state.leaderboardFilters.verificationLevel = .videoVerified

        XCTAssertNotEqual(initialKey, repetitionKey)
        XCTAssertNotEqual(repetitionKey, experienceKey)
        XCTAssertNotEqual(experienceKey, state.leaderboardRequestKey)
    }

    @MainActor
    func testRemoteLeaderboardPreservesServerTiesWhenUnavailableRowIsHidden() async {
        let repository = DemoRepository()
        let excludedProfile = makeProfile(username: "excluded_top_rank")
        let excludedLift = makeLift(userID: excludedProfile.id, weight: 400)
        let tiedProfileA = makeProfile(username: "filtered_tie_a")
        let tiedProfileB = makeProfile(username: "filtered_tie_b")
        let nextProfile = makeProfile(username: "filtered_next_rank")
        let entries = [
            LeaderboardEntry(rank: 1, profile: excludedProfile, lift: excludedLift, rankMovement: 0, score: 400, powerliftingBreakdown: nil),
            LeaderboardEntry(rank: 2, profile: tiedProfileA, lift: makeLift(userID: tiedProfileA.id, weight: 315), rankMovement: 0, score: 315, powerliftingBreakdown: nil),
            LeaderboardEntry(rank: 2, profile: tiedProfileB, lift: makeLift(userID: tiedProfileB.id, weight: 300), rankMovement: 0, score: 315, powerliftingBreakdown: nil),
            LeaderboardEntry(rank: 3, profile: nextProfile, lift: makeLift(userID: nextProfile.id, weight: 275), rankMovement: 0, score: 275, powerliftingBreakdown: nil)
        ]
        let store = CompetitionStore(
            repository: repository,
            leaderboardService: StaticLeaderboardService(entries: entries)
        )
        store.verifiedOnly = false

        await store.refreshLeaderboard()
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now).map(\.rank), [1, 2, 2, 3])

        var unavailableLift = excludedLift
        unavailableLift.moderationStatus = .unavailable
        repository.lifts.append(unavailableLift)
        let filtered = store.leaderboardEntries(referenceDate: .now)
        XCTAssertEqual(filtered.map(\.profile.id), [tiedProfileA.id, tiedProfileB.id, nextProfile.id])
        XCTAssertEqual(filtered.map(\.rank), [2, 2, 3])
    }

    @MainActor
    func testProfileRankingUsesCanonicalCurrentUserTotalEntry() async {
        let repository = DemoRepository()
        let profile = makeProfile(id: repository.currentProfile.id, username: "canonical_total")
        let lift = makeLift(userID: profile.id, weight: 500)
        let canonical = LeaderboardEntry(
            rank: 4,
            profile: profile,
            lift: lift,
            rankMovement: 1,
            score: 1_225,
            powerliftingBreakdown: nil
        )
        let store = CompetitionStore(
            repository: repository,
            leaderboardService: StaticLeaderboardService(entries: [canonical])
        )

        await store.refreshCurrentUserTotalEntry()

        XCTAssertEqual(store.currentUserTotalEntry?.rank, 4)
        XCTAssertEqual(store.currentUserTotalEntry?.score, 1_225)
        XCTAssertEqual(store.currentUserTotalEntry?.profile.id, repository.currentProfile.id)
    }

    @MainActor
    func testLeaderboardRefreshIgnoresAnOlderResponseAfterFiltersChange() async {
        let repository = DemoRepository()
        let service = GatedLeaderboardService()
        let store = CompetitionStore(repository: repository, leaderboardService: service)
        let profile = repository.currentProfile
        let staleLift = makeLift(userID: profile.id, weight: 315)
        let staleEntry = LeaderboardEntry(
            rank: 1,
            profile: profile,
            lift: staleLift,
            rankMovement: 0,
            score: 315,
            powerliftingBreakdown: nil
        )

        let firstRefresh = Task { await store.refreshLeaderboard() }
        while service.requests.count < 1 {
            await Task.yield()
        }
        store.filters.exerciseID = "bench"
        let secondRefresh = Task { await store.refreshLeaderboard() }
        while service.requests.count < 2 {
            await Task.yield()
        }

        service.release(request: 1, entries: [])
        await secondRefresh.value
        service.release(request: 0, entries: [staleEntry])
        await firstRefresh.value

        XCTAssertEqual(store.remoteLeaderboardEntries, [])
    }

    @MainActor
    func testLeaderboardRefreshDoesNotClearNewAccountResponse() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedLeaderboardService()
        let store = CompetitionStore(repository: repository, leaderboardService: service)
        let oldProfile = repository.currentProfile
        let oldLift = makeLift(userID: oldProfile.id, weight: 315)
        let oldEntry = LeaderboardEntry(
            rank: 1, profile: oldProfile, lift: oldLift,
            rankMovement: 0, score: 315, powerliftingBreakdown: nil
        )

        let oldRefresh = Task { await store.refreshLeaderboard() }
        while service.requests.count < 1 { await Task.yield() }

        var newProfile = oldProfile
        newProfile.id = UUID()
        newProfile.username = "new_account"
        repository.currentProfile = newProfile
        let newLift = makeLift(userID: newProfile.id, weight: 225)
        let newEntry = LeaderboardEntry(
            rank: 1, profile: newProfile, lift: newLift,
            rankMovement: 0, score: 225, powerliftingBreakdown: nil
        )
        let newRefresh = Task { await store.refreshLeaderboard() }
        while service.requests.count < 2 { await Task.yield() }

        service.release(request: 1, entries: [newEntry])
        await newRefresh.value
        service.release(request: 0, entries: [oldEntry])
        await oldRefresh.value

        XCTAssertEqual(store.remoteLeaderboardEntries, [newEntry])
    }

    @MainActor
    func testLeaderboardForegroundRejectsTwoSuspendedRequestsAfterViewerSwitchBack() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedLeaderboardService()
        let store = CompetitionStore(repository: repository, leaderboardService: service)
        let viewer = repository.currentProfile
        let filters = LeaderboardFilters(exerciseID: "bench", rankingType: .absolute)
        store.filters = filters
        func entry(score: Double) -> LeaderboardEntry {
            LeaderboardEntry(rank: 1, profile: viewer, lift: makeLift(userID: viewer.id, weight: score),
                             rankMovement: 0, score: score, powerliftingBreakdown: nil)
        }

        let first = Task { await store.refreshLeaderboard() }
        while service.requests.count < 1 { await Task.yield() }
        store.suspendRemotePresentation()
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now), [])

        repository.currentProfile.id = UUID()
        store.resumeRemotePresentation()
        let second = Task { await store.refreshLeaderboard() }
        while service.requests.count < 2 { await Task.yield() }
        store.suspendRemotePresentation()
        repository.currentProfile = viewer
        store.resumeRemotePresentation()
        let fresh = Task { await store.refreshLeaderboard() }
        while service.requests.count < 3 { await Task.yield() }

        let current = entry(score: 225)
        service.release(request: 2, entries: [current])
        await fresh.value
        service.release(request: 1, entries: [entry(score: 325)])
        service.release(request: 0, entries: [entry(score: 405)])
        await second.value
        await first.value

        XCTAssertEqual(store.filters, filters)
        XCTAssertEqual(store.remoteLeaderboardEntries, [current])
        XCTAssertFalse(store.isLeaderboardRequestPending)
    }

    @MainActor
    func testRankingNotificationOpensFocusedLeaderboardWithoutGymScope() async {
        let appState = AppState()
        await appState.enterDemoMode()
        appState.setRemotePresentationActive(true)
        await appState.verifyRemotePresentation()
        let notification = NotificationItem(
            id: UUID(), title: "Ranking update", message: "Your ranking changed.", kind: "Ranking",
            createdAt: .now, isRead: false,
            destination: NotificationDestination(
                kind: .leaderboard, exerciseID: "deadlift", rankingType: .absolute
            )
        )
        appState.notificationStore.replaceNotifications([notification])
        XCTAssertNotNil(appState.notificationStore.readyGeneration)

        appState.openNotification(id: notification.id, generation: appState.notificationStore.readyGeneration)

        XCTAssertEqual(appState.selectedTab, 1)
        XCTAssertEqual(appState.leaderboardFilters.exerciseID, "deadlift")
        XCTAssertNil(appState.leaderboardFilters.gymID)
        XCTAssertEqual(appState.leaderboardFilters.rankingType, .absolute)
        XCTAssertTrue(appState.verifiedOnly)
        XCTAssertNotNil(appState.leaderboardFocusRequestID)
        XCTAssertTrue(appState.notifications.first(where: { $0.id == notification.id })?.isRead == false)
    }

    @MainActor
    func testVideoBackedSubmissionUpdatesStoredLiftAndResolvesPlayback() async throws {
        let repository = DemoRepository()
        let gymID = UUID()
        repository.gyms = [Gym(id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)]
        repository.joinedGymIDs = [gymID]
        let store = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository),
            mediaUploadService: MockMediaUploadService()
        )
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liftrank-video-\(UUID().uuidString).mov")
        try Data([0x00]).write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let lift = await store.submitLift(
            exercise: MockData.exercises[2],
            weight: 585,
            unit: .pounds,
            reps: 1,
            isActual: true,
            bodyweight: repository.currentProfile.bodyweightPounds,
            date: .now,
            gymID: gymID,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: localURL,
            caption: "Playback regression",
            requestVerification: true
        )

        let submitted = try XCTUnwrap(lift)
        let stored = try XCTUnwrap(repository.lifts.first { $0.id == submitted.id })
        XCTAssertEqual(stored.evidenceStatus, .videoBacked)
        XCTAssertEqual(stored.verificationStatus, .videoVerified)
        XCTAssertNotNil(stored.videoAssetID)
        XCTAssertEqual(stored.localVideoURL, localURL)
        let playbackURL = await store.playbackURL(for: stored)
        XCTAssertEqual(playbackURL, localURL)
    }

    @MainActor
    func testFailedVideoUploadLeavesSelfReportedLiftWithoutMediaReference() async throws {
        let repository = DemoRepository()
        let gymID = UUID()
        repository.gyms = [Gym(id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)]
        repository.joinedGymIDs = [gymID]
        let store = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository),
            mediaUploadService: FailingMediaUploadService()
        )
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liftrank-failed-video-\(UUID().uuidString).mov")
        try Data([0x00]).write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let lift = await store.submitLift(
            exercise: MockData.exercises[2],
            weight: 585,
            unit: .pounds,
            reps: 1,
            isActual: true,
            bodyweight: repository.currentProfile.bodyweightPounds,
            date: .now,
            gymID: gymID,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: localURL,
            caption: "Failed upload regression",
            requestVerification: true
        )

        let submitted = try XCTUnwrap(lift)
        XCTAssertEqual(submitted.evidenceStatus, .selfReported)
        XCTAssertEqual(submitted.verificationStatus, .selfReported)
        XCTAssertNil(submitted.videoAssetID)
        XCTAssertNil(submitted.localVideoURL)
        XCTAssertNil(submitted.remoteVideoURL)
        XCTAssertFalse(repository.lifts.contains {
            $0.id == submitted.id &&
                ($0.videoAssetID != nil || $0.localVideoURL != nil || $0.remoteVideoURL != nil)
        })
        XCTAssertEqual(store.uploadProgress, 0)
    }

    func testRemoteEstimatedLiftReconstructsOneRepMaxAndMapsApprovedRemovalProtection() throws {
        let performedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let dto = CompetitiveLiftDTO(
            id: UUID(), userID: UUID(), exerciseID: "bench", gymID: UUID().uuidString,
            weight: 100, unit: "kg", reps: 5, bodyweight: 90, visibility: "Public",
            verification: "Self Reported", caption: "", performedAt: performedAt,
            createdAt: performedAt, repetitions: 5, isActualOneRepMax: false,
            competitiveMovement: CompetitiveMovement.barbellBenchPress.rawValue,
            evidenceStatus: "self_reported", moderationStatus: "clear", weightPerHand: false,
            leaderboardEligibleAt: performedAt, updatedAt: performedAt, videoAssetID: nil,
            approvedEvidenceStoragePath: nil, evidenceStoragePath: nil,
            reviewStatus: "approved", evidencePublic: false,
            equipmentType: "Equipped", variation: "Paused bench"
        )

        let submission = try XCTUnwrap(dto.submission)

        XCTAssertEqual(
            submission.estimatedOneRepMax,
            RankingCalculator.epleyOneRepMax(
                weight: RankingCalculator.kilogramsToPounds(100),
                repetitions: 5
            ),
            accuracy: 0.001
        )
        XCTAssertTrue(submission.requiresCoordinatedRemoval)
        XCTAssertEqual(submission.equipmentType, .equipped)
        XCTAssertEqual(submission.variation, "Paused bench")
    }

    func testRemoteLiftDecodesWithoutRestrictedBodyweightFields() throws {
        let data = Data("""
        {
            "id": "00000000-0000-0000-0000-000000000001",
            "user_id": "00000000-0000-0000-0000-000000000002",
            "exercise_id": "bench", "gym_id": null,
            "weight": 100, "unit": "kg", "reps": 5, "repetitions": 5,
            "visibility": "Public", "verification": "Self Reported", "caption": "",
            "performed_at": "2026-11-01T12:00:00Z", "created_at": "2026-11-01T12:00:00Z",
            "updated_at": "2026-11-01T12:00:00Z", "is_actual_one_rep_max": false,
            "competitive_movement": null, "evidence_status": "self_reported",
            "moderation_status": "clear", "weight_per_hand": false,
            "leaderboard_eligible_at": null, "video_asset_id": null,
            "approved_evidence_storage_path": "protected/lift.mov",
            "pending_evidence_storage_path": null, "evidence_storage_path": null,
            "review_status": "approved", "evidence_public": false
        }
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let dto = try decoder.decode(CompetitiveLiftDTO.self, from: data)
        let submission = try XCTUnwrap(dto.submission)

        XCTAssertNil(dto.bodyweight)
        XCTAssertEqual(submission.normalizedWeightKilograms, 100)
        XCTAssertEqual(submission.repetitions, 5)
        XCTAssertEqual(submission.bodyweightMultiple, 0)
        XCTAssertTrue(submission.requiresCoordinatedRemoval)
    }

    func testRemoteLiftWithUnknownStatusRemainsInOwnerHistoryButIsWithheldFromVisitors() throws {
        let payload: [String: Any] = [
            "id": UUID().uuidString, "user_id": UUID().uuidString,
            "exercise_id": "bench", "weight": 100, "unit": "kg", "reps": 5,
            "visibility": "Public", "verification": "Video Verified",
            "caption": "", "repetitions": 5, "is_actual_one_rep_max": false, "weight_per_hand": false,
            "performed_at": "2026-11-01T12:00:00Z", "created_at": "2026-11-01T12:00:00Z",
            "updated_at": "2026-11-01T12:00:00Z",
            "evidence_status": "video_backed", "moderation_status": "clear", "video_asset_id": UUID().uuidString,
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let valid = try decoder.decode(CompetitiveLiftDTO.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertNotNil(valid.submission(visibleTo: nil))
        let visitorID = UUID()
        for key in ["evidence_status", "moderation_status", "review_status"] {
            var unknown = payload
            unknown["id"] = UUID().uuidString
            unknown[key] = "future_state"
            let rows = try decoder.decode([CompetitiveLiftDTO].self, from: JSONSerialization.data(withJSONObject: [unknown, payload]))
            let ownerRows = rows.compactMap { $0.submission(visibleTo: valid.userID) }
            XCTAssertEqual(ownerRows.count, 2)
            let record = try XCTUnwrap(ownerRows.first)
            XCTAssertTrue(record.hasUnavailableStatus)
            XCTAssertEqual(record.resolvedEvidenceStatus.displayName, "Status unavailable")
            XCTAssertEqual(record.normalizedWeightKilograms, 100)
            XCTAssertEqual(record.repetitions, 5)
            XCTAssertEqual(record.performedAt, valid.performedAt)
            XCTAssertNil(record.videoAssetID)
            XCTAssertTrue(record.requiresCoordinatedRemoval)
            XCTAssertEqual(record.verificationStatus, .selfReported)
            XCTAssertEqual(rows.compactMap { $0.submission(visibleTo: visitorID) }.map(\.id), [valid.id])
            XCTAssertEqual(rows.compactMap { $0.submission(visibleTo: nil) }.map(\.id), [valid.id])
        }

        var unknownAudience = payload
        unknownAudience["visibility"] = "future_audience"
        let dto = try decoder.decode(CompetitiveLiftDTO.self, from: JSONSerialization.data(withJSONObject: unknownAudience))
        XCTAssertNil(dto.submission(visibleTo: dto.userID))
    }

    func testUnavailableLiftsStayInOwnerHistoryWithoutEnteringComparisonsOrRankings() {
        let owner = makeProfile()
        let visitor = makeProfile()
        let supported = makeLift(userID: owner.id, weight: 225, exerciseID: "bench")
        var unknown = makeLift(userID: owner.id, weight: 405, exerciseID: "bench", hasVideo: true)
        unknown.moderationStatus = .unavailable
        let rival = makeLift(userID: visitor.id, weight: 315, exerciseID: "bench")
        let submissions = [supported, unknown, rival]
        XCTAssertEqual(Set(ProfileLiftVideoLibrary.visibleLifts(
            for: owner.id, viewerID: owner.id, allLifts: submissions, includeLiftsWithoutVideo: true
        ).map(\.id)), Set([supported.id, unknown.id]))
        XCTAssertEqual(ProfileLiftVideoLibrary.visibleLifts(
            for: owner.id, viewerID: visitor.id, allLifts: submissions, includeLiftsWithoutVideo: true
        ).map(\.id), [supported.id])
        XCTAssertTrue(ProfileLiftVideoLibrary.visibleLifts(for: owner.id, viewerID: owner.id, allLifts: submissions).isEmpty)
        XCTAssertEqual(RankingCalculator.bestSubmittedLift(exerciseID: "bench", submissions: submissions)?.id, rival.id)
        let rankings = RankingCalculator.leaderboardEntries(
            profiles: [owner, visitor], lifts: submissions, rankingType: .absolute, verifiedOnly: false,
            currentUserID: owner.id, exerciseID: "bench"
        )
        XCTAssertEqual(rankings.first(where: { $0.profile.id == owner.id })?.lift.id, supported.id)
        XCTAssertEqual(RankingCalculator.rivalLiftComparisons(
            ownID: owner.id, rivalID: visitor.id, lifts: submissions
        ).first?.ownLift.id, supported.id)
    }

    @MainActor
    func testServerRankAndScoreArePreservedWhenUnsupportedRepresentativeIsHidden() async {
        let owner = makeProfile()
        let visitor = makeProfile()
        var unknown = makeLift(userID: owner.id, weight: 405)
        unknown.evidenceStatus = .unavailable
        let unsupported = LeaderboardEntry(rank: 3, profile: owner, lift: unknown, rankMovement: 4, score: 900, powerliftingBreakdown: nil)
        let supported = LeaderboardEntry(rank: 8, profile: visitor, lift: makeLift(userID: visitor.id, weight: 225),
                                         rankMovement: -2, score: 742, powerliftingBreakdown: nil)
        let store = CompetitionStore(repository: DemoRepository(), leaderboardService: StaticLeaderboardService(entries: [unsupported, supported]))
        await store.refreshLeaderboard()
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now), [supported])
    }

    @MainActor
    func testComparisonRechecksPublicLiftStatusWithoutHydratingSharedSetIDs() async throws {
        let viewer = UUID(), target = UUID()
        let supported = UUID(), unknownReview = UUID(), missing = UUID(), privateLift = UUID(), changed = UUID()
        let ownSet = UUID(), targetSet = UUID(), unknownSource = UUID()
        let rpcRows = [supported, unknownReview, missing, privateLift, changed].map {
            comparisonRPCRow(id: $0, ownerID: target)
        } + [
            comparisonRPCRow(id: ownSet, ownerID: viewer, source: "Shared workout set"),
            comparisonRPCRow(id: targetSet, ownerID: target, source: "Shared workout set"),
            comparisonRPCRow(id: unknownReview, ownerID: target, source: "Shared workout set"),
            comparisonRPCRow(id: unknownSource, ownerID: target, source: "future source"),
        ]
        let response = try JSONSerialization.data(withJSONObject: ["records": rpcRows, "workout_sets_shared": true])
        let fixture = ComparisonReadFixture(rpc: response, rows: [
            supported: try comparisonValidationRow(id: supported, ownerID: target),
            unknownReview: try comparisonValidationRow(id: unknownReview, ownerID: target, review: "future review"),
            privateLift: try comparisonValidationRow(id: privateLift, ownerID: target, visibility: "Private"),
            changed: try comparisonValidationRow(id: changed, ownerID: target, weight: 120),
        ])
        let compared = try await comparisonRecords(fixture: fixture, viewer: viewer, target: target)
        XCTAssertEqual(Set(compared.lifts.map(\.id)), Set([supported, ownSet, targetSet, unknownReview]))
        XCTAssertEqual(compared.lifts.first { $0.id == supported }?.resolvedEvidenceStatus, .videoBacked)
        XCTAssertEqual(compared.lifts.filter { $0.comparisonSource == "Shared workout set" }.count, 3)
        XCTAssertTrue(compared.lifts.allSatisfy { $0.videoAssetID == nil && $0.remoteVideoURL == nil })
        let batches = await fixture.batches
        XCTAssertEqual(batches, [Set([supported, unknownReview, missing, privateLift, changed])])

        let onlySets = try JSONSerialization.data(withJSONObject: [
            "records": rpcRows.filter { $0["source"] as? String == "Shared workout set" },
            "workout_sets_shared": false,
        ])
        let setsFixture = ComparisonReadFixture(rpc: onlySets, rows: [:])
        let sets = try await comparisonRecords(fixture: setsFixture, viewer: viewer, target: target)
        XCTAssertEqual(sets.lifts.map(\.id), [ownSet])
        let noBatches = await setsFixture.batches
        XCTAssertTrue(noBatches.isEmpty)
    }

    @MainActor
    func testComparisonValidationBatchesAndFailsClosedOnDeniedOrMismatchedOwner() async throws {
        let viewer = UUID(), target = UUID()
        let ids = (0..<101).map { _ in UUID() }
        let rpcRows = ids.map { comparisonRPCRow(id: $0, ownerID: target) }
        let response = try JSONSerialization.data(withJSONObject: ["records": rpcRows, "workout_sets_shared": true])
        let valid = try Dictionary(uniqueKeysWithValues: ids.map { ($0, try comparisonValidationRow(id: $0, ownerID: target)) })
        let fixture = ComparisonReadFixture(rpc: response, rows: valid)
        let compared = try await comparisonRecords(fixture: fixture, viewer: viewer, target: target)
        XCTAssertEqual(compared.lifts.count, 101)
        let batches = await fixture.batches
        XCTAssertEqual(batches.map(\.count).sorted(), [1, 100])

        let denied = ComparisonReadFixture(rpc: response, rows: [:], validationStatus: 403)
        let mismatch = ComparisonReadFixture(rpc: response, rows: [
            ids[0]: try comparisonValidationRow(id: ids[0], ownerID: viewer),
        ])
        for invalid in [denied, mismatch] {
            do {
                _ = try await comparisonRecords(fixture: invalid, viewer: viewer, target: target)
                XCTFail("A denied or contradictory comparison lookup must fail.")
            } catch let error as LiftRankServiceError {
                XCTAssertEqual(error, .permissionDenied)
            }
        }
    }

    private func comparisonRPCRow(id: UUID, ownerID: UUID, source: String = "Public lift submission") -> [String: Any] {
        [
            "id": id.uuidString, "user_id": ownerID.uuidString, "source": source,
            "exercise_id": "bench", "exercise_name": "Bench press",
            "kilograms": 100, "reps": 1, "equipment": "Raw", "variation": "Paused",
            "per_hand": false, "performed_at": "2026-11-01T12:00:00Z",
        ]
    }

    private func comparisonValidationRow(
        id: UUID, ownerID: UUID, review: String = "approved", visibility: String = "Public", weight: Double = 100
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "id": id.uuidString, "user_id": ownerID.uuidString, "exercise_id": "bench",
            "weight": weight, "unit": "kg", "repetitions": 1, "is_actual_one_rep_max": false,
            "equipment_type": "Raw", "variation": "Paused", "weight_per_hand": false,
            "performed_at": "2026-11-01T12:00:00Z", "visibility": visibility,
            "evidence_status": "video_backed", "moderation_status": "clear", "review_status": review,
        ])
    }

    @MainActor
    private func comparisonRecords(
        fixture: ComparisonReadFixture, viewer: UUID, target: UUID
    ) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        let base = URL(string: "https://example.test")!
        let client = SupabaseClient(supabaseURL: base, supabaseKey: "test")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let database = PostgrestClient(configuration: .init(
            url: base.appendingPathComponent("rest/v1"),
            headers: ["Authorization": "Bearer captured-viewer"],
            fetch: { try await fixture.fetch($0) }, decoder: decoder, retryEnabled: false
        ))
        return try await SupabaseLiftService(client: client).comparisonRecords(with: target, viewerID: viewer, database: database)
    }

    @MainActor
    func testCompetitionStoreOwnsVerificationServiceMutation() async throws {
        let repository = DemoRepository()
        let lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        repository.lifts = [lift]
        let store = CompetitionStore(
            repository: repository,
            verificationService: MockVerificationService(repository: repository)
        )
        let updated = await store.updateVerification(
            for: lift,
            status: .rejected,
            note: "Invalid evidence"
        )

        XCTAssertEqual(updated?.verificationStatus, .rejected)
        XCTAssertEqual(
            repository.lifts.first { $0.id == lift.id }?.verificationStatus,
            .rejected
        )
    }

    @MainActor
    func testCompetitionVerificationDoesNotApplyPreviousUsersResponse() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        repository.lifts = [lift]
        let service = GatedVerificationService(updatedStatus: .rejected)
        let store = CompetitionStore(repository: repository, verificationService: service)

        let update = Task {
            await store.updateVerification(for: lift, status: .rejected, note: "Invalid evidence")
        }
        while !service.requestStarted {
            await Task.yield()
        }

        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newUsersLift = makeLift(userID: newUserID, weight: 225)
        repository.lifts = [newUsersLift]
        service.release(lift: lift)
        let updated = await update.value

        XCTAssertNil(updated)
        XCTAssertEqual(repository.lifts, [newUsersLift])
    }

    @MainActor
    func testCompetitionPlaybackRefreshesSignedMediaInsteadOfReusingStaleURL() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.localVideoURL = nil
        lift.remoteVideoURL = URL(string: "https://example.test/expired-signed-video")
        lift.videoAssetID = UUID()
        repository.lifts = [lift]
        let media = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, mediaUploadService: media)
        let requestLift = lift
        for forceRefresh in [false, true] {
            media.requestStarted = false
            let playback = Task { await store.playbackURL(for: requestLift, forceRefresh: forceRefresh) }
            for _ in 0..<200 where !media.requestStarted { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(media.requestStarted)
            media.release()
            let result = await playback.value
            XCTAssertEqual(result, URL(fileURLWithPath: "/tmp/gated-playback.mov"))
        }
    }

    @MainActor
    func testCompetitionPlaybackDoesNotUpdatePreviousUsersLift() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        var remoteLift = lift
        remoteLift.localVideoURL = nil
        remoteLift.remoteVideoURL = nil
        remoteLift.videoAssetID = UUID()
        repository.lifts = [remoteLift]
        let mediaService = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, mediaUploadService: mediaService)

        let playback = Task { await store.playbackURL(for: remoteLift) }
        while !mediaService.requestStarted {
            await Task.yield()
        }

        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newUsersLift = makeLift(userID: newUserID, weight: 225)
        repository.lifts = [newUsersLift]
        mediaService.release()
        let url = await playback.value

        XCTAssertNil(url)
        XCTAssertEqual(repository.lifts, [newUsersLift])
    }

    @MainActor
    func testSuspendedPlaybackCannotRestoreAnUrlForTheSameViewer() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.localVideoURL = nil
        lift.remoteVideoURL = nil
        lift.videoAssetID = UUID()
        repository.lifts = [lift]
        let media = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, mediaUploadService: media)

        let original = Task { await store.playbackURL(for: lift) }
        while !media.requestStarted { await Task.yield() }
        store.suspendRemotePresentation()
        let suspended = await store.playbackURL(for: lift)
        XCTAssertNil(suspended)
        store.resumeRemotePresentation()
        media.release()
        let stale = await original.value
        XCTAssertNil(stale)
    }

    @MainActor
    func testUnavailableStatusRevokesPendingAndWarmPlaybackWithTheSameAsset() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.videoAssetID = UUID()
        let service = ToggleLiftService(submissions: [lift])
        let media = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, liftService: service, mediaUploadService: media)
        await store.refreshProductionData()
        let originalGeneration = store.playbackAccessGeneration
        let signing = Task { await store.playbackURL(for: lift) }
        while !media.requestStarted { await Task.yield() }

        var unknown = lift
        unknown.moderationStatus = .unavailable
        service.submissionsToReturn = [unknown]
        do {
            try await store.removeSubmission(lift)
            XCTFail("The fresh owner record must block removal even before the history refresh.")
        } catch {}
        XCTAssertTrue(service.removedIDs.isEmpty)
        await store.refreshProductionData(force: true)
        media.release()
        let stale = await signing.value
        XCTAssertNil(stale)
        XCTAssertFalse(store.isPlaybackProofCurrent(lift, viewerID: lift.userID, generation: originalGeneration))
        let unknownURL = await store.playbackURL(for: unknown)
        XCTAssertNil(unknownURL)
        XCTAssertEqual(store.currentUserLifts, [unknown])
    }

    @MainActor
    func testReplacingProofEvictsTheWarmUrlAndRejectsItsRenderIdentity() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.videoAssetID = UUID()
        let service = ToggleLiftService(submissions: [lift])
        let media = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, liftService: service, mediaUploadService: media)
        await store.refreshProductionData()
        let oldGeneration = store.playbackAccessGeneration
        let initial = Task { await store.playbackURL(for: lift) }
        while !media.requestStarted { await Task.yield() }
        media.release()
        let initialURL = await initial.value
        XCTAssertNotNil(initialURL)

        var replacement = lift
        replacement.videoAssetID = UUID()
        service.submissionsToReturn = [replacement]
        // Exact detail reads can update a previously loaded instance of the same lift.
        let refreshed = try? await store.authorizedLiftForPresentation(lift)
        XCTAssertEqual(refreshed?.videoAssetID, replacement.videoAssetID)
        XCTAssertFalse(store.isPlaybackProofCurrent(lift, viewerID: lift.userID, generation: oldGeneration))
        let oldURL = await store.playbackURL(for: lift)
        XCTAssertNil(oldURL)
        XCTAssertTrue(store.isPlaybackProofCurrent(replacement, viewerID: lift.userID, generation: store.playbackAccessGeneration))
    }

    @MainActor
    func testFreshAuthorizedDetailPlaysEvenWhenItFallsOutsideCachedHistory() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var lift = makeLift(userID: UUID(), weight: 405)
        lift.videoAssetID = UUID()
        repository.lifts = []
        let media = GatedPlaybackMediaService()
        let store = CompetitionStore(repository: repository, liftService: ToggleLiftService(submissions: [lift]), mediaUploadService: media)

        let resolved = try await store.authorizedLiftForPresentation(lift)
        let authorized = try XCTUnwrap(resolved)
        XCTAssertTrue(repository.lifts.isEmpty)
        let playback = Task { await store.playbackURL(for: authorized) }
        while !media.requestStarted { await Task.yield() }
        let authorizedURL = URL(string: "https://example.test/current-proof.mp4")!
        media.release(url: authorizedURL)
        let playbackURL = await playback.value
        XCTAssertEqual(playbackURL, authorizedURL)
    }

    @MainActor
    func testPointReadProofChangesRevokeWarmAndPendingPlaybackOutsideCachedHistory() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let viewerID = repository.currentProfile.id
        var lift = makeLift(userID: viewerID, weight: 405)
        lift.videoAssetID = UUID()
        repository.lifts = []
        let service = ToggleLiftService(submissions: [lift])
        let media = GatedPlaybackMediaService()
        var now = Date.now
        let store = CompetitionStore(repository: repository, liftService: service, mediaUploadService: media, now: { now })

        let unconfirmed = await store.playbackURL(for: lift)
        XCTAssertNil(unconfirmed)
        XCTAssertFalse(media.requestStarted)
        let resolved = try await store.authorizedLiftForPresentation(lift)
        let authorized = try XCTUnwrap(resolved)
        let initial = Task { await store.playbackURL(for: authorized) }
        while !media.requestStarted { await Task.yield() }
        media.release()
        let initiallySigned = await initial.value
        let warm = await store.playbackURL(for: authorized)
        XCTAssertNotNil(initiallySigned)
        XCTAssertEqual(warm, initiallySigned)
        let firstGeneration = store.playbackAccessGeneration

        now = now.addingTimeInterval(301)
        media.requestStarted = false
        let renewal = Task { await store.playbackURL(for: authorized) }
        while !media.requestStarted { await Task.yield() }
        var replacement = lift
        replacement.videoAssetID = UUID()
        service.submissionsToReturn = [replacement]
        let replacementRead = try await store.authorizedLiftForPresentation(lift)
        XCTAssertEqual(replacementRead?.videoAssetID, replacement.videoAssetID)
        XCTAssertNotEqual(store.playbackAccessGeneration, firstGeneration)
        XCTAssertFalse(store.isPlaybackProofCurrent(authorized, viewerID: viewerID, generation: firstGeneration))
        media.release()
        let oldRenewal = await renewal.value
        XCTAssertNil(oldRenewal)
        XCTAssertTrue(repository.lifts.isEmpty)

        let replacementGeneration = store.playbackAccessGeneration
        var unavailable = replacement
        unavailable.moderationStatus = .unavailable
        service.submissionsToReturn = [unavailable]
        let unavailableRead = try await store.authorizedLiftForPresentation(replacement)
        XCTAssertEqual(unavailableRead?.hasUnavailableStatus, true)
        XCTAssertEqual(unavailableRead?.weight, lift.weight)
        XCTAssertNotEqual(store.playbackAccessGeneration, replacementGeneration)
        XCTAssertFalse(store.isPlaybackProofCurrent(replacement, viewerID: viewerID, generation: replacementGeneration))
        let revoked = await store.playbackURL(for: replacement)
        XCTAssertNil(revoked)
        XCTAssertFalse(store.isSupportedLeaderboardLift(replacement))
        XCTAssertTrue(repository.lifts.isEmpty)
    }

    @MainActor
    func testCompetitionSubmissionDoesNotApplyPreviousUsersResponse() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let gymID = UUID()
        repository.gyms = [Gym(
            id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas",
            memberCount: 0, verifiedLiftCount: 0
        )]
        repository.joinedGymIDs = [gymID]
        let service = GatedSubmitLiftService()
        let store = CompetitionStore(repository: repository, liftService: service)

        let submission = Task {
            await store.submitLift(
                exercise: MockData.exercises[0], weight: 225, unit: .pounds, reps: 1,
                isActual: true, bodyweight: 200, date: .now, gymID: gymID,
                equipment: .raw, visibility: .publicLift, videoURL: nil,
                caption: "", requestVerification: false
            )
        }
        while !service.requestStarted {
            await Task.yield()
        }

        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newUsersLift = makeLift(userID: newUserID, weight: 225)
        repository.lifts = [newUsersLift]
        service.release()
        let result = await submission.value

        XCTAssertNil(result)
        XCTAssertEqual(repository.lifts, [newUsersLift])
    }

    @MainActor
    func testWorkoutStreakCountsConsecutiveQualifyingWeeks() {
        let appState = AppState()

        let calendar = Calendar.current
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 7, day: 22, hour: 12))!
        XCTAssertEqual(appState.workoutStreak(referenceDate: referenceDate), 0)

        for daysAgo in 0...2 {
            let performedAt = calendar.date(byAdding: .day, value: -daysAgo, to: referenceDate)!
            appState.repository.completedWorkouts.append(makeCompletedWorkout(completedAt: performedAt))
        }

        XCTAssertEqual(appState.workoutStreak(referenceDate: referenceDate), 1)
    }

    func testWorkoutLiftIDFallbackRecognizesConventionalDeadliftForStrengthAndAwards() throws {
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.exercises[0].exerciseID = "conventional_deadlift"
        workout.exercises[0].exerciseName = "Conventional deadlift"
        workout.exercises[0].rankingExerciseID = nil
        workout.sets[0].reps = 5

        let estimatedDeadlift = try XCTUnwrap(
            RankingCalculator.strengthPerformances(from: [workout]).first { $0.exerciseID == "deadlift" }
        )
        XCTAssertEqual(
            estimatedDeadlift.estimatedOneRepMaxKilograms,
            RankingCalculator.poundsToKilograms(262.5),
            accuracy: 0.001
        )

        workout.sets[0].reps = 1
        XCTAssertEqual(
            RankingCalculator.achievementEligibleOneRepWeights(lifts: [], completedWorkouts: [workout])["deadlift"],
            RankingCalculator.poundsToKilograms(225)
        )
    }

    func testWorkoutHistoryCalendarHandlesMonthBoundariesAndMultipleWorkoutsPerDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2

        let july = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        let julyFourMorning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 4, hour: 8)))
        let julyFourEvening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 4, hour: 18)))
        let augustOne = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 1, hour: 9)))
        let workouts = [
            makeCompletedWorkout(completedAt: julyFourMorning),
            makeCompletedWorkout(completedAt: julyFourEvening),
            makeCompletedWorkout(completedAt: augustOne)
        ]

        let days = WorkoutHistoryCalendarData.days(in: july, workouts: workouts, calendar: calendar)
        XCTAssertEqual(days.count, 35)
        XCTAssertEqual(days.prefix(2).compactMap(\.date).count, 0)
        XCTAssertEqual(
            days.first { day in
                day.date.map { calendar.component(.day, from: $0) == 4 } ?? false
            }?.workoutCount,
            2
        )

        let selected = WorkoutHistoryCalendarData.workouts(on: julyFourMorning, from: workouts, calendar: calendar)
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(selected.first?.completedAt, julyFourEvening)
    }

    func testWorkoutHistoryCalendarRetainsLeadingDatesAcrossMonthsAndRange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 1

        let september = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)))
        let septemberDays = WorkoutHistoryCalendarData.days(in: september, workoutCountsByDay: [:], calendar: calendar)
        let septemberDates = septemberDays.compactMap(\.date)
        XCTAssertEqual(septemberDates.count, 30)
        XCTAssertEqual(septemberDates.prefix(5).map { calendar.component(.day, from: $0) }, [1, 2, 3, 4, 5])

        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 15)))
        for offset in [-1, 2] {
            let checkpoint = try XCTUnwrap(calendar.date(byAdding: .year, value: offset, to: reference))
            let days = WorkoutHistoryCalendarData.days(in: checkpoint, workoutCountsByDay: [:], calendar: calendar)
            let dateComponents = calendar.dateComponents([.year, .month], from: checkpoint)
            let expectedCount = try XCTUnwrap(calendar.range(of: .day, in: .month, for: checkpoint)?.count)
            let dates = days.compactMap(\.date)
            XCTAssertEqual(dates.count, expectedCount)
            XCTAssertTrue(dates.allSatisfy {
                let components = calendar.dateComponents([.year, .month], from: $0)
                return components.year == dateComponents.year && components.month == dateComponents.month
            })
        }
    }

    func testProfileHistoryDateRangesUseExpectedCutoffs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 12)))

        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day], from: ProfileHistoryDateRange.thirtyDays.startDate(from: reference, calendar: calendar)!),
            DateComponents(year: 2026, month: 9, day: 4)
        )
        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day], from: ProfileHistoryDateRange.oneYear.startDate(from: reference, calendar: calendar)!),
            DateComponents(year: 2025, month: 10, day: 4)
        )
        XCTAssertNil(ProfileHistoryDateRange.allTime.startDate(from: reference, calendar: calendar))
    }

    @MainActor
    func testWorkoutCompletionFindsNewBodyweightRepetitionAndWorkoutMilestoneUnlocks() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let earlierWorkouts = (0..<13).map { index -> CompletedWorkout in
            var workout = makeCompletedWorkout(completedAt: .now.addingTimeInterval(Double(-index - 1) * 60))
            workout.sets[0].reps = 1
            return workout
        }
        var bodyweightWorkout = makeCompletedWorkout(completedAt: .now.addingTimeInterval(-900))
        bodyweightWorkout.exercises[0].trackingType = ExerciseTrackingKind.bodyweightReps.rawValue
        bodyweightWorkout.exercises[0].rankingExerciseID = nil
        bodyweightWorkout.sets[0].weight = nil
        bodyweightWorkout.sets[0].reps = 986
        repository.completedWorkouts = earlierWorkouts + [bodyweightWorkout]
        repository.achievementUnlocks = []
        repository.refreshAchievementUnlocks()
        let alreadyEarned = Set(repository.achievementUnlocks.map(\.title))

        XCTAssertEqual(repository.computedStatistics().totalWorkouts, 14)
        XCTAssertEqual(repository.computedStatistics().totalWorkingSetRepetitions, 999)
        XCTAssertFalse(alreadyEarned.contains("1,000 Reps"))
        XCTAssertFalse(alreadyEarned.contains("15 Workouts"))

        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        let pullUp = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "pull_up" })
        appState.addExercisesToActiveWorkout([pullUp])
        let exercise = try XCTUnwrap(appState.activeWorkout?.exercises.first)
        var finalSet = try XCTUnwrap(appState.setLogs(for: exercise).first)
        finalSet.weight = nil
        finalSet.reps = 1
        repository.updateWorkoutSetLog(finalSet)
        XCTAssertTrue(appState.applyWorkoutSetCompletion(finalSet, isComplete: true, source: .manual))

        let completed = try XCTUnwrap(appState.finishActiveWorkout(effort: 3, notes: ""))
        XCTAssertEqual(completed.completedWorkingSets.first?.reps, 1)
        XCTAssertEqual(repository.completedWorkouts.count, 15)
        XCTAssertEqual(repository.computedStatistics().totalWorkingSetRepetitions, 1_000)

        let projectedUnlocks = repository.achievementUnlocks.map(\.title)
        let newlyEarned = WorkoutSummaryView.newlyUnlockedTitles(
            projected: projectedUnlocks,
            alreadyEarned: alreadyEarned
        )
        XCTAssertTrue(newlyEarned.contains("1,000 Reps"))
        XCTAssertTrue(newlyEarned.contains("15 Workouts"))
        XCTAssertEqual(Set(newlyEarned), Set(projectedUnlocks).subtracting(alreadyEarned))
        XCTAssertTrue(Set(alreadyEarned).isDisjoint(with: newlyEarned))
    }

    @MainActor
    func testRepeatedWorkoutHistoryCalendarProjectionPerformance() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let selectedDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 20)))
        let workouts = (0..<5_000).map { index in
            makeCompletedWorkout(
                completedAt: calendar.date(byAdding: .day, value: -(index % 1_825), to: selectedDate)!
                    .addingTimeInterval(TimeInterval(index % 24) * 3_600)
            )
        }
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = workouts
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        _ = store.workoutHistoryPresentation(
            displayedMonth: selectedDate,
            selectedDate: selectedDate,
            referenceDate: selectedDate
        )
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = store.workoutHistoryPresentation(
                    displayedMonth: selectedDate,
                    selectedDate: selectedDate,
                    referenceDate: selectedDate
                )
            }
        }
    }

    @MainActor
    func testWorkoutHistoryPresentationInvalidatesWhenCompletedWorkoutsChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let selectedDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 20, hour: 12)))
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = TrainingProgressStore(repository: repository, calendar: calendar)

        XCTAssertEqual(
            store.workoutHistoryPresentation(
                displayedMonth: selectedDate,
                selectedDate: selectedDate,
                referenceDate: selectedDate
            ).workoutCount,
            0
        )

        repository.completedWorkouts.append(makeCompletedWorkout(completedAt: selectedDate))
        let presentation = store.workoutHistoryPresentation(
            displayedMonth: selectedDate,
            selectedDate: selectedDate,
            referenceDate: selectedDate
        )

        XCTAssertEqual(presentation.workoutCount, 1)
        XCTAssertEqual(presentation.selectedWorkouts.count, 1)
        XCTAssertEqual(
            presentation.calendarDays.first { day in
                day.date.map { calendar.isDate($0, inSameDayAs: selectedDate) } ?? false
            }?.workoutCount,
            1
        )
    }

    func testWorkoutHistoryCalendarSupportsLeapMonthAndEmptyHistory() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 1
        let february = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 15)))

        let days = WorkoutHistoryCalendarData.days(in: february, workouts: [], calendar: calendar)
        XCTAssertEqual(days.compactMap(\.date).count, 29)
        XCTAssertTrue(days.allSatisfy { $0.workoutCount == 0 })
        XCTAssertTrue(WorkoutHistoryCalendarData.workouts(on: nil, from: [], calendar: calendar).isEmpty)
    }

    func testWorkoutHistoryCalendarPlacesAugustFirstInItsSaturdayCell() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 1
        let august = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 15)))

        let days = WorkoutHistoryCalendarData.days(in: august, workouts: [], calendar: calendar)

        let augustFirst = try XCTUnwrap(days.compactMap(\.date).first {
            calendar.component(.day, from: $0) == 1
        })
        XCTAssertEqual(calendar.component(.weekday, from: augustFirst), 7)
    }

    func testWorkoutHistoryCalendarIncludesEveryDayOfOctober2026() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.firstWeekday = 1
        let october = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 15)))

        let days = WorkoutHistoryCalendarData.days(in: october, workouts: [], calendar: calendar)
        let datedDays = days.compactMap(\.date)

        XCTAssertEqual(datedDays.count, 31)
        XCTAssertEqual(datedDays.first.map { calendar.component(.day, from: $0) }, 1)
        XCTAssertEqual(datedDays.last.map { calendar.component(.day, from: $0) }, 31)
        XCTAssertTrue(datedDays.allSatisfy { calendar.component(.month, from: $0) == 10 })
    }

    func testWorkoutHistoryCalendarDayIDsDoNotCollideWithWeekdayHeaders() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.firstWeekday = 1
        let september = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 15)))

        let days = WorkoutHistoryCalendarData.days(in: september, workouts: [], calendar: calendar)

        XCTAssertTrue(days.allSatisfy { $0.id >= 7 })
        XCTAssertEqual(Set(days.map(\.id)).count, days.count)
        XCTAssertEqual(days.compactMap(\.date).map { calendar.component(.day, from: $0) }.prefix(5), [1, 2, 3, 4, 5])
    }

    @MainActor
    func testWorkoutHistoryPresentationBrowsesOneYearBackAndTwoYearsForward() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let referenceDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 15)))
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = TrainingProgressStore(repository: repository, calendar: calendar)

        let presentation = store.workoutHistoryPresentation(
            displayedMonth: referenceDate,
            selectedDate: nil,
            referenceDate: referenceDate
        )
        let oneYearBack = try XCTUnwrap(calendar.date(byAdding: .year, value: -1, to: referenceDate))
        let twoYearsForward = try XCTUnwrap(calendar.date(byAdding: .year, value: 2, to: referenceDate))
        let backDays = WorkoutHistoryCalendarData.days(in: oneYearBack, workouts: [], calendar: calendar).compactMap(\.date)
        let forwardDays = WorkoutHistoryCalendarData.days(in: twoYearsForward, workouts: [], calendar: calendar).compactMap(\.date)

        XCTAssertLessThanOrEqual(presentation.firstBrowsableMonth, WorkoutHistoryCalendarData.monthStart(for: oneYearBack, calendar: calendar))
        XCTAssertGreaterThanOrEqual(presentation.lastBrowsableMonth, WorkoutHistoryCalendarData.monthStart(for: twoYearsForward, calendar: calendar))
        XCTAssertEqual(backDays.first.map { calendar.component(.day, from: $0) }, 1)
        XCTAssertEqual(forwardDays.first.map { calendar.component(.day, from: $0) }, 1)
        XCTAssertTrue(backDays.allSatisfy { calendar.component(.year, from: $0) == 2025 })
        XCTAssertTrue(forwardDays.allSatisfy { calendar.component(.year, from: $0) == 2028 })
    }

    func testWorkoutHistoryWeekdaySymbolsFollowCalendarWeekStart() {
        var sundayStart = Calendar(identifier: .gregorian)
        sundayStart.firstWeekday = 1
        XCTAssertEqual(WorkoutHistoryCalendarData.weekdaySymbols(calendar: sundayStart), ["S", "M", "T", "W", "T", "F", "S"])

        var mondayStart = Calendar(identifier: .gregorian)
        mondayStart.firstWeekday = 2
        XCTAssertEqual(WorkoutHistoryCalendarData.weekdaySymbols(calendar: mondayStart), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func testWorkoutHistoryCalendarPreservesLocalDatesAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 2

        let march = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12)))
        let marchDates = WorkoutHistoryCalendarData.days(in: march, workoutCountsByDay: [:], calendar: calendar).compactMap(\.date)
        XCTAssertEqual(marchDates.count, 31)
        XCTAssertEqual(marchDates.map { calendar.component(.day, from: $0) }, Array(1...31))
        let springForwardDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        XCTAssertEqual(try XCTUnwrap(calendar.dateInterval(of: .day, for: springForwardDate)).duration, TimeInterval(23 * 60 * 60))

        let november = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12)))
        let novemberDates = WorkoutHistoryCalendarData.days(in: november, workoutCountsByDay: [:], calendar: calendar).compactMap(\.date)
        XCTAssertEqual(novemberDates.count, 30)
        XCTAssertEqual(novemberDates.map { calendar.component(.day, from: $0) }, Array(1...30))
        let fallBackDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12)))
        XCTAssertEqual(try XCTUnwrap(calendar.dateInterval(of: .day, for: fallBackDate)).duration, TimeInterval(25 * 60 * 60))

        let firstOneThirty = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 1, minute: 30)))
        let secondOneThirty = firstOneThirty.addingTimeInterval(60 * 60)
        XCTAssertTrue(calendar.isDate(firstOneThirty, inSameDayAs: secondOneThirty))
        let workouts = [makeCompletedWorkout(completedAt: firstOneThirty), makeCompletedWorkout(completedAt: secondOneThirty)]
        XCTAssertEqual(WorkoutHistoryCalendarData.workouts(on: firstOneThirty, from: workouts, calendar: calendar).count, 2)
    }

    @MainActor
    func testWorkoutStreakRemainsActiveDuringAnIncompleteCurrentWeek() {
        let appState = AppState()

        let calendar = Calendar.current
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 7, day: 20, hour: 12))!
        for day in [13, 15, 17] {
            let completedAt = calendar.date(from: DateComponents(year: 2026, month: 7, day: day, hour: 12))!
            appState.repository.completedWorkouts.append(makeCompletedWorkout(completedAt: completedAt))
        }

        XCTAssertEqual(appState.workoutStreak(referenceDate: referenceDate), 1)
    }

    @MainActor
    func testDatedBodyweightCreateEditDeleteKeepsLatestValueAcrossRelaunch() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        repository.currentProfile.bodyweightPounds = 0
        let olderDate = Date(timeIntervalSince1970: 1_800_000_000)
        let newerDate = olderDate.addingTimeInterval(14 * 86_400)
        let older = BodyweightEntry(
            id: UUID(), week: 1, targetDate: olderDate, actual: 205, notes: ""
        )
        let newer = BodyweightEntry(
            id: UUID(), week: 2, targetDate: newerDate, actual: 198, notes: ""
        )
        let appState = AppState(repository: repository)

        try await appState.saveBodyweight(older, original: nil, ownerID: repository.currentProfile.id)
        try await appState.saveBodyweight(newer, original: nil, ownerID: repository.currentProfile.id)
        XCTAssertEqual(repository.bodyweightEntries.count, 2)
        XCTAssertEqual(repository.currentProfile.bodyweightPounds, 198)

        var editedOlder = older
        editedOlder.actual = 203
        try await appState.saveBodyweight(editedOlder, original: older, ownerID: repository.currentProfile.id)

        XCTAssertEqual(repository.currentProfile.bodyweightPounds, 198)
        XCTAssertEqual(ProfileDataAuthority.latestLoggedBodyweight(
            profilePounds: repository.currentProfile.bodyweightPounds,
            entries: repository.bodyweightEntries
        ), 198)

        repository.persistWorkoutSnapshot()
        var restored = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(restored.currentProfile.bodyweightPounds, 198)
        XCTAssertEqual(restored.bodyweightEntries.first { $0.id == older.id }?.actual, 203)
        XCTAssertEqual(restored.bodyweightEntries.first { $0.id == newer.id }?.actual, 198)

        try await AppState(repository: restored).deleteBodyweight(newer, ownerID: restored.currentProfile.id)
        restored.persistWorkoutSnapshot()
        restored = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(restored.currentProfile.bodyweightPounds, 203)
        XCTAssertEqual(restored.bodyweightEntries.map(\.id), [older.id])

        try await AppState(repository: restored).deleteBodyweight(editedOlder, ownerID: restored.currentProfile.id)
        restored.persistWorkoutSnapshot()
        restored = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(restored.currentProfile.bodyweightPounds, 0)
        XCTAssertTrue(restored.bodyweightEntries.isEmpty)
    }

    @MainActor
    func testWorkoutFeedbackIsSavedAndReplacesSameDayEntry() {
        let appState = makePlannedAppState()
        guard let session = appState.workoutSessions.first else {
            XCTFail("Expected a seeded workout session")
            return
        }

        appState.completeWorkout(session, effort: 4, notes: "Strong session")
        appState.completeWorkout(session, effort: 5, notes: "Updated note")

        let feedback = appState.workoutFeedback.filter { $0.sessionID == session.id }
        XCTAssertEqual(feedback.count, 1)
        XCTAssertEqual(feedback.first?.effort, 5)
        XCTAssertEqual(feedback.first?.notes, "Updated note")
    }

    @MainActor
    func testLiftCannotBeSubmittedForUnjoinedGym() async {
        let appState = AppState()
        let unjoinedGym = Gym(id: UUID(), name: "Unjoined Gym", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)
        appState.repository.gyms = [unjoinedGym]

        let submission = await appState.submitLift(
            exercise: MockData.exercises[2],
            weight: 315,
            unit: .pounds,
            reps: 1,
            isActual: true,
            bodyweight: 210,
            date: .now,
            gymID: unjoinedGym.id,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: nil,
            caption: "",
            requestVerification: false
        )

        XCTAssertNil(submission)
        XCTAssertNil(appState.lastSubmissionResult)
        XCTAssertFalse(appState.currentUserLifts.contains { $0.gymID == unjoinedGym.id })
    }

    @MainActor
    func testLeaderboardFiltersByRankingCardScopes() {
        let repository = DemoRepository()
        var profile = makeProfile(id: repository.currentProfile.id)
        profile.city = "Austin"
        profile.state = "Texas"
        profile.sexCategory = .male
        let gymID = UUID()
        var lift = makeLift(userID: profile.id, weight: 405)
        lift.gymID = gymID
        repository.currentProfile = profile
        repository.profiles = [profile]
        repository.lifts = [lift]
        let store = CompetitionStore(repository: repository)
        store.verifiedOnly = false

        var gymFilters = LeaderboardFilters(exerciseID: "deadlift")
        gymFilters.gymID = gymID
        store.filters = gymFilters
        let gymEntries = store.leaderboardEntries(referenceDate: .now)
        XCTAssertFalse(gymEntries.isEmpty)
        XCTAssertTrue(gymEntries.allSatisfy { $0.lift.gymID == gymID })

        var cityFilters = LeaderboardFilters(exerciseID: "deadlift")
        cityFilters.city = repository.currentProfile.city
        cityFilters.state = repository.currentProfile.state
        store.filters = cityFilters
        let cityEntries = store.leaderboardEntries(referenceDate: .now)
        XCTAssertFalse(cityEntries.isEmpty)
        XCTAssertTrue(cityEntries.allSatisfy { $0.profile.city == repository.currentProfile.city && $0.profile.state == repository.currentProfile.state })

        var weightClassFilters = LeaderboardFilters(exerciseID: nil)
        weightClassFilters.sexCategory = repository.currentProfile.sexCategory
        weightClassFilters.weightClassID = RankingCalculator.weightClass(
            for: repository.currentProfile.bodyweightPounds,
            sexCategory: repository.currentProfile.sexCategory,
            classes: WeightClassCatalog.all
        )?.id
        store.filters = weightClassFilters
        let weightClassEntries = store.leaderboardEntries(referenceDate: .now)
        XCTAssertFalse(weightClassEntries.isEmpty)
        XCTAssertTrue(weightClassEntries.allSatisfy { entry in
            RankingCalculator.weightClass(
                for: entry.lift.bodyweightAtLift,
                sexCategory: entry.profile.sexCategory,
                classes: WeightClassCatalog.all
            )?.id == weightClassFilters.weightClassID
        })
    }

    @MainActor
    func testLeaderboardFilterNormalizationPreservesGymScope() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let profile = makeProfile()
        let gymID = UUID()
        var lift = makeLift(userID: profile.id, weight: 405)
        lift.gymID = gymID
        repository.currentProfile = profile
        repository.profiles = [profile]
        repository.lifts = [lift]
        let store = CompetitionStore(repository: repository)
        store.filters = LeaderboardFilters(exerciseID: nil, rankingType: .total, gymID: gymID)

        store.normalizeFilters()

        XCTAssertEqual(store.filters.gymID, gymID)
        XCTAssertEqual(store.leaderboardEntries(referenceDate: .now).map(\.lift.id), [lift.id])
    }

    @MainActor
    func testLeaderboardTimeRangesUseConfiguredCalendarAndRollingCutoff() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        calendar.firstWeekday = 2
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(
                year: year, month: month, day: day, hour: hour, minute: minute
            )))
        }

        let referenceDate = try date(2026, 6, 1, 0, 15)
        let profile = makeProfile()
        var sundayLift = makeLift(userID: profile.id, weight: 315)
        sundayLift.performedAt = try date(2026, 5, 31, 23, 59)
        var mondayLift = makeLift(userID: profile.id, weight: 405)
        mondayLift.performedAt = try date(2026, 6, 1, 0, 0)

        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.currentProfile = profile
        repository.profiles = [profile]
        repository.lifts = [sundayLift, mondayLift]
        let store = CompetitionStore(repository: repository, calendar: calendar, now: { referenceDate })
        store.verifiedOnly = false
        store.filters = LeaderboardFilters(exerciseID: "deadlift", timeRange: "This week")

        XCTAssertEqual(store.leaderboardEntries(referenceDate: referenceDate).map(\.lift.id), [mondayLift.id])

        var cutoffLift = makeLift(userID: profile.id, weight: 425)
        cutoffLift.performedAt = try XCTUnwrap(calendar.date(byAdding: .day, value: -90, to: referenceDate))
        var beforeCutoffLift = makeLift(userID: profile.id, weight: 430)
        beforeCutoffLift.performedAt = cutoffLift.performedAt.addingTimeInterval(-1)
        repository.lifts = [cutoffLift, beforeCutoffLift]
        store.filters.timeRange = "Last 90 days"

        XCTAssertEqual(store.leaderboardEntries(referenceDate: referenceDate).map(\.lift.id), [cutoffLift.id])
    }

    func testTieHandlingUsesSameDisplayedRank() {
        let profileA = MockData.demoProfile
        var profileB = MockData.demoProfile
        profileB.id = UUID()
        profileB.username = "tie"
        let liftA = makeLift(userID: profileA.id, weight: 300)
        let liftB = makeLift(userID: profileB.id, weight: 300)
        let entries = RankingCalculator.leaderboardEntries(
            profiles: [profileA, profileB],
            lifts: [liftA, liftB],
            rankingType: .absolute,
            verifiedOnly: true,
            currentUserID: nil
        )
        XCTAssertEqual(entries.map(\.rank), [1, 1])
    }

    func testBestLiftSelection() {
        let lower = makeLift(userID: MockData.demoUserID, weight: 225)
        let higher = makeLift(userID: MockData.demoUserID, weight: 315)
        XCTAssertEqual(RankingCalculator.bestLift(exerciseID: "deadlift", submissions: [lower, higher])?.estimatedOneRepMax, 315)
    }

    func testBestLiftSelectionResolvesCanonicalCompetitiveMovementIDs() {
        var canonical = makeLift(
            userID: MockData.demoUserID,
            weight: 315,
            exerciseID: "conventional-deadlift"
        )
        canonical.competitiveMovement = .conventionalDeadlift

        XCTAssertEqual(
            RankingCalculator.bestLift(exerciseID: "deadlift", submissions: [canonical])?.estimatedOneRepMax,
            315
        )
    }

    func testWorkoutVolumeAndEstimatedMax() {
        let entry = WorkoutExerciseEntry(
            id: UUID(),
            planID: MockData.defaultWorkoutPlanID,
            week: 1,
            date: .now,
            day: "Monday",
            workout: "Push + Quads",
            exercise: "Incline DB Press",
            muscleGroup: "Upper Chest",
            targetSets: 3,
            targetReps: "8-10",
            sets: [
                WorkoutSetEntry(id: UUID(), weight: 100, reps: 10, rpe: 7),
                WorkoutSetEntry(id: UUID(), weight: 120, reps: 8, rpe: 9)
            ],
            isDone: true,
            notes: ""
        )
        XCTAssertEqual(entry.volume, 1960)
        XCTAssertEqual(entry.estimatedMax, 152, accuracy: 0.001)
    }

    func testTrainingExerciseLibraryHasBodyPartCoverage() {
        let library = MockData.trainingExerciseLibrary
        let bodyParts = Set(library.map(\.bodyPart))

        let active = MockData.selectableTrainingExercises
        let original = MockData.originalTrainingExercises
        XCTAssertEqual(original.count, 566)
        XCTAssertEqual(library.count, 1_019)
        XCTAssertEqual(active.count, 708)
        let originalIDs = Set(original.map(\.id))
        XCTAssertTrue(originalIDs.isSubset(of: Set(library.map(\.id))))
        XCTAssertEqual(originalIDs.intersection(active.map(\.id)).count, 255)
        XCTAssertEqual(Set(library.filter { MockData.canWriteExercise($0.id, updatedWrites: false) }.map(\.id)), originalIDs)
        XCTAssertTrue(MockData.canWriteExercise("custom_local", updatedWrites: false))
        XCTAssertEqual(library.filter { MockData.canSelectExercise($0.id) }.count, 708)
        XCTAssertEqual(Set(active.map(\.trackingType)), Set(ExerciseTrackingKind.allCases.map(\.rawValue)))
        XCTAssertEqual(active.first { $0.id == "db_farmer_carry" }?.trackingType, "Weight + Time")
        let frames = active.map { RepDBExerciseMedia.imageURLs(for: $0.id) }
        XCTAssertEqual(frames.filter { $0.count == 2 }.count, 523)
        XCTAssertEqual(frames.filter { $0.count == 1 }.count, 185)
        XCTAssertTrue(frames.joined().allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(bodyParts.contains("Chest"))
        XCTAssertTrue(bodyParts.contains("Back"))
        XCTAssertTrue(bodyParts.contains("Quads"))
        XCTAssertTrue(bodyParts.contains("Hamstrings"))
        XCTAssertTrue(bodyParts.contains("Glutes"))
        XCTAssertTrue(bodyParts.contains("Shoulders"))
        XCTAssertTrue(bodyParts.contains("Core"))
        XCTAssertTrue(library.allSatisfy { !$0.defaultReps.isEmpty && $0.defaultSets > 0 })
    }

    func testTrainingExerciseLibraryHasEquipmentCoverage() {
        let equipment = Set(MockData.trainingExerciseLibrary.map(\.equipment))

        XCTAssertTrue(equipment.contains("Barbell"))
        XCTAssertTrue(equipment.contains("Dumbbell"))
        XCTAssertTrue(equipment.contains("Cable"))
        XCTAssertTrue(equipment.contains("Machine"))
        XCTAssertTrue(equipment.contains("Bodyweight"))
    }

    func testEquipmentExerciseExpansionContainsGenericMachineAdditions() {
        let expansion = PopularExerciseCatalog.exercises
        let counts = Dictionary(grouping: expansion, by: \.equipment).mapValues(\.count)

        XCTAssertEqual(expansion.count, 530)
        XCTAssertEqual(counts["Machine"], 108)
        XCTAssertEqual(counts["Smith Machine"], 24)
        XCTAssertEqual(counts["Cable"], 91)
        XCTAssertEqual(counts["Dumbbell"], 87)
        XCTAssertEqual(counts["Barbell"], 63)
        XCTAssertEqual(counts["Bodyweight"], 76)
        XCTAssertEqual(counts["Kettlebell"], 39)
        XCTAssertEqual(counts["Band"], 26)
        XCTAssertEqual(counts["Cardio"], 16)
        XCTAssertEqual(Set(expansion.map(\.id)).count, expansion.count)
        XCTAssertEqual(Set(expansion.map { $0.name.lowercased() }).count, expansion.count)
        XCTAssertTrue(expansion.allSatisfy {
            !$0.name.isEmpty &&
            !$0.bodyPart.isEmpty &&
            !$0.workoutCategory.isEmpty &&
            $0.defaultSets > 0 &&
            !$0.defaultReps.isEmpty &&
            $0.defaultRestSeconds > 0
        })
    }

    func testCombinedTrainingLibraryHasUniqueIdentifiers() {
        let library = MockData.trainingExerciseLibrary
        XCTAssertEqual(Set(library.map(\.id)).count, library.count)
        let active = MockData.selectableTrainingExercises
        XCTAssertEqual(Set(active.map { $0.name.lowercased() }).count, active.count)
    }

    func testBrandAliasesResolveToGenericExercises() {
        let library = MockData.trainingExerciseLibrary
        let dyRowMatches = library.filter { $0.matchesSearch("Hammer Strength D.Y. Row") }
        let superInclineMatches = library.filter { $0.matchesSearch("Hammer Super Incline") }
        let wideChestMatches = library.filter { $0.matchesSearch("Hammer Wide Chest") }
        let isoLateralInclineMatches = library.filter { $0.matchesSearch("Hammer Iso-Lateral Incline Press") }

        XCTAssertEqual(dyRowMatches.map(\.id), ["machine_iso_lateral_underhand_row"])
        XCTAssertEqual(superInclineMatches.map(\.id), ["machine_high_incline_chest_press"])
        XCTAssertEqual(wideChestMatches.map(\.id), ["machine_wide_grip_chest_press"])
        XCTAssertEqual(Set(isoLateralInclineMatches.map(\.id)), ["machine_iso_lateral_incline_press", "machine_mts_iso_lateral_incline_press", "machine_high_incline_chest_press"])
        XCTAssertFalse(library.contains { $0.name.localizedCaseInsensitiveContains("Hammer Strength") })
    }

    func testIsoLateralMachinePressAndPullVariantsAreDistinctCatalogExercises() {
        let expectedIDs: Set<String> = [
            "machine_iso_lateral_incline_press",
            "machine_iso_lateral_decline_press",
            "machine_iso_lateral_shoulder_press",
            "machine_iso_lateral_high_row",
            "machine_iso_lateral_low_row",
            "machine_iso_lateral_front_pulldown"
        ]
        let catalog = Dictionary(uniqueKeysWithValues: PopularExerciseCatalog.exercises.map { ($0.id, $0) })

        XCTAssertTrue(expectedIDs.isSubset(of: Set(catalog.keys)))
        XCTAssertEqual(catalog["machine_iso_lateral_incline_press"]?.name, "Iso-Lateral Incline Press")
        XCTAssertTrue(expectedIDs.allSatisfy { catalog[$0]?.equipment == "Machine" })
    }

    func testAllPlannedGenericMachineMovementsArePresent() {
        let expectedIDs: Set<String> = [
            "machine_iso_lateral_underhand_row",
            "machine_plate_loaded_horizontal_bench_press",
            "machine_high_incline_chest_press",
            "machine_wide_grip_chest_press",
            "machine_front_lat_pulldown",
            "machine_plate_loaded_pec_fly",
            "machine_shrug",
            "machine_grip",
            "machine_neck_flexion",
            "machine_neck_extension",
            "machine_lateral_neck_flexion",
            "machine_linear_45_leg_press",
            "machine_iso_lateral_leg_press",
            "machine_iso_lateral_leg_curl",
            "machine_ground_base_squat",
            "machine_ground_base_rotational_twist"
        ]
        let libraryIDs = Set(MockData.trainingExerciseLibrary.map(\.id))
        XCTAssertTrue(expectedIDs.isSubset(of: libraryIDs))
    }

    func testWorkoutSetKeyboardNavigationMovesAcrossEachSet() {
        let first = makeSetLog(setNumber: 1)
        let second = makeSetLog(setNumber: 2)
        let third = makeSetLog(setNumber: 3)
        let logs = [second, third, first]

        let focuses = WorkoutSetInputNavigator.orderedFocuses(for: logs)

        XCTAssertEqual(focuses, [
            WorkoutSetInputFocus(logID: first.id, field: .weight),
            WorkoutSetInputFocus(logID: first.id, field: .reps),
            WorkoutSetInputFocus(logID: second.id, field: .weight),
            WorkoutSetInputFocus(logID: second.id, field: .reps),
            WorkoutSetInputFocus(logID: third.id, field: .weight),
            WorkoutSetInputFocus(logID: third.id, field: .reps)
        ])
        XCTAssertEqual(
            WorkoutSetInputNavigator.next(after: focuses[0], in: logs),
            WorkoutSetInputFocus(logID: first.id, field: .reps)
        )
        XCTAssertEqual(
            WorkoutSetInputNavigator.next(after: focuses[1], in: logs),
            WorkoutSetInputFocus(logID: second.id, field: .weight)
        )
        XCTAssertNil(WorkoutSetInputNavigator.next(after: focuses[5], in: logs))
    }

    func testWorkoutSetKeyboardNavigationIncludesNewlyAddedSet() {
        let first = makeSetLog(setNumber: 1)
        let second = makeSetLog(setNumber: 2)

        XCTAssertEqual(
            WorkoutSetInputNavigator.next(
                after: WorkoutSetInputFocus(logID: first.id, field: .reps),
                in: [first, second]
            ),
            WorkoutSetInputFocus(logID: second.id, field: .weight)
        )
        XCTAssertNil(
            WorkoutSetInputNavigator.next(
                after: WorkoutSetInputFocus(logID: second.id, field: .reps),
                in: [first, second]
            )
        )
    }

    func testWorkoutSetKeyboardNavigationSkipsWeightForBodyweightTracking() {
        let first = makeSetLog(setNumber: 1)
        let second = makeSetLog(setNumber: 2)

        XCTAssertEqual(
            WorkoutSetInputNavigator.orderedFocuses(for: [second, first], trackingKind: .bodyweightReps),
            [
                WorkoutSetInputFocus(logID: first.id, field: .reps),
                WorkoutSetInputFocus(logID: second.id, field: .reps)
            ]
        )
        XCTAssertEqual(
            WorkoutSetInputNavigator.next(
                after: WorkoutSetInputFocus(logID: first.id, field: .reps),
                in: [first, second],
                trackingKind: .bodyweightReps
            ),
            WorkoutSetInputFocus(logID: second.id, field: .reps)
        )
    }

    func testExerciseTrackingKindDefinesRequiredInputs() {
        XCTAssertTrue(ExerciseTrackingKind.weightReps.requiresWeight)
        XCTAssertFalse(ExerciseTrackingKind.bodyweightReps.requiresWeight)
        XCTAssertFalse(ExerciseTrackingKind.repsOnly.requiresWeight)
        XCTAssertFalse(ExerciseTrackingKind.time.requiresWeight)
        XCTAssertTrue(ExerciseTrackingKind.assistedBodyweight.requiresWeight)
        XCTAssertTrue(ExerciseTrackingKind.weightTime.requiresWeight)
        XCTAssertEqual(ExerciseTrackingKind.time.repsHeader, "TIME")
    }

    @MainActor
    func testAllTrackingKindsAndConflictingStartsPreserveDraftAcrossRelaunch() throws {
        for unit in UnitSystem.allCases {
            let disk = InMemoryWorkoutPersistenceStore()
            let repository = DemoRepository(workoutPersistenceStore: disk)
            let store = ActiveWorkoutStore(repository: repository)
            let original = try XCTUnwrap(store.startFreestyle(gymID: nil, bodyweight: nil, unit: unit))
            let exercises = try ExerciseTrackingKind.allCases.map { kind in
                try XCTUnwrap(MockData.selectableTrainingExercises.first { $0.trackingType == kind.rawValue })
            }
            store.addExercises(exercises)
            let draft = try XCTUnwrap(store.workout)
            XCTAssertEqual(draft.exercises.count, 6)
            for snapshot in draft.exercises {
                let kind = ExerciseTrackingKind(try XCTUnwrap(snapshot.trackingType))
                var set = try XCTUnwrap(store.setLogs(for: snapshot).first)
                set.reps = kind.usesDuration ? 45 : 8
                set.weight = kind.requiresWeight ? MeasurementFormatting.convert(20, from: .kilograms, to: unit) : nil
                set.recordedUnit = unit
                set.isComplete = true
                store.updateSet(set)
            }
            let logs = repository.workoutSetLogs
            XCTAssertNil(store.startFreestyle(name: "Different workout", gymID: nil, bodyweight: nil, unit: unit))
            XCTAssertEqual(store.workout?.id, original.id)
            repository.persistWorkoutSnapshot()
            let restored = DemoRepository(workoutPersistenceStore: disk)
            XCTAssertEqual(restored.activeWorkout, draft)
            XCTAssertEqual(restored.workoutSetLogs, logs)
            for log in logs where log.workoutID == original.id && log.isComplete {
                XCTAssertEqual(log.recordedUnit, unit)
                if let weight = log.weight {
                    XCTAssertEqual(MeasurementFormatting.normalizeToKilograms(weight, unit: unit), 20, accuracy: 0.0001)
                }
            }
        }
    }

    @MainActor
    func testDeletingWorkoutSetRenumbersRemainingSets() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        let exercise = try XCTUnwrap(appState.activeWorkout?.exercises.first)
        let originalLogs = appState.setLogs(for: exercise).sorted { $0.setNumber < $1.setNumber }
        XCTAssertGreaterThanOrEqual(originalLogs.count, 3)

        appState.deleteSetLog(originalLogs[1])

        XCTAssertEqual(
            appState.setLogs(for: exercise).sorted { $0.setNumber < $1.setNumber }.map(\.setNumber),
            Array(1..<originalLogs.count)
        )
        let added = try XCTUnwrap(appState.addSetLog(to: exercise))
        XCTAssertEqual(added.setNumber, originalLogs.count)
    }

    @MainActor
    func testDeletedPlannedWorkoutSetDoesNotReappearAfterRelaunch() throws {
        let store = InMemoryWorkoutPersistenceStore()
        let firstRepository = makePlannedRepository(workoutPersistenceStore: store)
        let firstState = AppState(repository: firstRepository)
        let prescription = try XCTUnwrap(firstRepository.workoutPrescriptions.first { $0.sets >= 3 })
        let session = try XCTUnwrap(firstRepository.workoutSessions.first { $0.id == prescription.sessionID })

        XCTAssertTrue(firstState.startWorkout(session))
        let exercise = try XCTUnwrap(firstState.activeWorkout?.exercises.first {
            $0.sourcePrescriptionID == prescription.id
        })
        let originalLogs = firstState.setLogs(for: exercise)
        XCTAssertGreaterThanOrEqual(originalLogs.count, 3)

        firstState.deleteSetLog(originalLogs[1])
        XCTAssertEqual(firstState.setLogs(for: exercise).count, originalLogs.count - 1)
        firstRepository.persistWorkoutSnapshot()

        let restoredRepository = DemoRepository(workoutPersistenceStore: store)
        let restoredStore = ActiveWorkoutStore(repository: restoredRepository)
        let restoredExercise = try XCTUnwrap(restoredStore.workout?.exercises.first)

        XCTAssertEqual(restoredStore.setLogs(for: restoredExercise).count, originalLogs.count - 1)
        XCTAssertFalse(restoredStore.setLogs(for: restoredExercise).contains { $0.id == originalLogs[1].id })
    }

    @MainActor
    func testDeletedSetDoesNotBlockActiveExerciseCompletion() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        let exercise = try XCTUnwrap(appState.activeWorkout?.exercises.first)
        let originalLogs = appState.setLogs(for: exercise).sorted { $0.setNumber < $1.setNumber }
        XCTAssertGreaterThanOrEqual(originalLogs.count, 3)

        appState.deleteSetLog(originalLogs[2])
        for var log in appState.setLogs(for: exercise) {
            log.weight = 135
            log.reps = 5
            log.isComplete = true
            appState.updateSetLog(log)
        }

        let progress = appState.activeWorkoutExerciseProgress(for: exercise)
        XCTAssertEqual(progress.plannedWorkingSets, originalLogs.count - 1)
        XCTAssertEqual(progress.completedWorkingSets, originalLogs.count - 1)
        XCTAssertTrue(progress.isComplete)
        XCTAssertEqual(appState.activeWorkoutFinishReadiness, .ready)
    }

    func testCompositeBodyPartsResolveToMultipleHighlightedRegions() {
        XCTAssertEqual(
            Set(ExerciseBodyRegionResolver.regions(for: "Chest/Triceps")),
            Set([.chest, .arms])
        )
        XCTAssertEqual(
            Set(ExerciseBodyRegionResolver.regions(for: "Quads/Glutes")),
            Set([.upperLegs, .glutes])
        )
        XCTAssertEqual(
            Set(ExerciseBodyRegionResolver.regions(for: "Back/Core")),
            Set([.back, .core])
        )
    }

    func testEveryCatalogExerciseHasSpecificBodyRegionArtwork() {
        let unexpectedFallbacks = MockData.trainingExerciseLibrary.filter { exercise in
            ExerciseBodyRegionResolver.regions(for: exercise.bodyPart) == [.fullBody] &&
                !exercise.bodyPart.localizedCaseInsensitiveContains("full body")
        }
        XCTAssertTrue(unexpectedFallbacks.isEmpty, "Missing body-region mapping for: \(unexpectedFallbacks.map(\.bodyPart))")
    }

    @MainActor
    func testUserCanAddWorkoutEntry() {
        let repository = DemoRepository()
        let initialCount = repository.workoutEntries.count
        let entry = WorkoutExerciseEntry(
            id: UUID(),
            planID: MockData.defaultWorkoutPlanID,
            week: 1,
            date: .now,
            day: "Friday",
            workout: "Freestyle Workout",
            exercise: "Cable row",
            muscleGroup: "Back",
            targetSets: 3,
            targetReps: "10-12",
            sets: [WorkoutSetEntry(id: UUID(), weight: 120, reps: 12, rpe: 8)],
            isDone: true,
            notes: "Added by user"
        )

        repository.addWorkoutEntry(entry)

        XCTAssertEqual(repository.workoutEntries.count, initialCount + 1)
        XCTAssertEqual(repository.workoutEntries.first?.exercise, "Cable row")
        XCTAssertTrue(repository.workoutEntries.first?.isDone == true)
    }

    @MainActor
    func testDeletingWorkoutPlanRemovesOnlyThatPlansEntries() {
        let repository = DemoRepository()
        let plan = WorkoutPlan(id: UUID(), name: "Test Plan", createdAt: .now)
        let entry = WorkoutExerciseEntry(
            id: UUID(),
            planID: plan.id,
            week: 1,
            date: .now,
            day: "Friday",
            workout: "Pull",
            exercise: "Cable row",
            muscleGroup: "Back",
            targetSets: 3,
            targetReps: "10-12",
            sets: [],
            isDone: false,
            notes: ""
        )

        repository.addWorkoutPlan(plan)
        repository.addWorkoutEntry(entry)

        XCTAssertTrue(repository.workoutPlans.contains { $0.id == plan.id })
        XCTAssertTrue(repository.workoutEntries.contains { $0.planID == plan.id })

        repository.deleteWorkoutPlan(plan)

        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
        XCTAssertFalse(repository.workoutEntries.contains { $0.planID == plan.id })
    }


    @MainActor

    func testRelativeTimeFormatterDoesNotShowSeconds() {
        let now = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(LiftTimeFormatter.relativeNoSeconds(from: now.addingTimeInterval(-20), now: now), "Just now")
        XCTAssertEqual(LiftTimeFormatter.relativeNoSeconds(from: now.addingTimeInterval(-90), now: now), "1 min ago")
        XCTAssertFalse(LiftTimeFormatter.relativeNoSeconds(from: now.addingTimeInterval(-20), now: now).contains("sec"))
    }

    @MainActor
    func testProgramBuilderCanCloneAndDeleteWeeks() {
        let repository = makePlannedRepository()
        guard let planID = repository.workoutPlans.first?.id,
              let originalWeek = repository.workoutWeeks.first(where: { $0.planID == planID && $0.weekNumber == 1 }) else {
            XCTFail("Expected seeded week")
            return
        }
        let originalSessionCount = repository.workoutSessions.filter { $0.weekID == originalWeek.id }.count
        let originalPrescriptionCount = repository.workoutPrescriptions.count
        let nextWeekNumber = (repository.workoutWeeks.map(\.weekNumber).max() ?? 0) + 1

        let clonedWeek = repository.cloneWorkoutWeek(originalWeek)

        XCTAssertNotEqual(clonedWeek.id, originalWeek.id)
        XCTAssertEqual(clonedWeek.weekNumber, nextWeekNumber)
        XCTAssertEqual(repository.workoutSessions.filter { $0.weekID == clonedWeek.id }.count, originalSessionCount)
        XCTAssertGreaterThan(repository.workoutPrescriptions.count, originalPrescriptionCount)

        repository.deleteWorkoutWeek(clonedWeek)

        XCTAssertFalse(repository.workoutWeeks.contains { $0.id == clonedWeek.id })
        XCTAssertFalse(repository.workoutSessions.contains { $0.weekID == clonedWeek.id })
    }

    @MainActor
    func testCancelFreestyleWorkoutRemovesSession() {
        let appState = AppState()
        let session = appState.startFreestyleSession()

        appState.cancelWorkout(session)

        XCTAssertFalse(appState.workoutSessions.contains { $0.id == session.id })
        XCTAssertTrue(appState.prescriptions(for: session).isEmpty)
    }

    @MainActor
    func testCancelPlannedWorkoutClearsTodaysSetLogsOnly() {
        let appState = makePlannedAppState()
        guard let session = appState.workoutSessions.first(where: { $0.name != "Freestyle Workout" }),
              let prescription = appState.prescriptions(for: session).first else {
            XCTFail("Expected seeded planned workout")
            return
        }

        var log = appState.addSetLog(to: prescription)
        log.weight = 225
        log.reps = 5
        log.isComplete = true
        appState.updateSetLog(log)

        appState.cancelWorkout(session)

        XCTAssertTrue(appState.workoutSessions.contains { $0.id == session.id })
        XCTAssertTrue(appState.activeSetLogs(for: prescription).isEmpty)
    }

    @MainActor
    func testCustomExerciseCanBeSavedAndAddedToSession() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first else {
            XCTFail("Expected selected week")
            return
        }
        let session = appState.addSession(to: week, day: "Friday", name: "Arms")

        guard let exercise = appState.saveCustomExercise(name: "Cable Bayesian Curl", bodyPart: "Arms", equipment: "Cable", trackingType: "Weight + Reps") else {
            XCTFail("Expected custom exercise")
            return
        }
        appState.addExercise(exercise, to: session, sets: 3, reps: "10-15", restSeconds: 90)

        XCTAssertTrue(appState.customTrainingExercises.contains { $0.name == "Cable Bayesian Curl" })
        XCTAssertEqual(exercise.trackingType, "Weight + Reps")
        XCTAssertTrue(appState.prescriptions(for: session).contains { prescription in
            prescription.exerciseName == "Cable Bayesian Curl" &&
            prescription.sets == 3 &&
            prescription.reps == "10-15" &&
            prescription.restSeconds == 90
        })
    }

    @MainActor
    func testWorkoutSummaryProjectedStreakUsesThreeDistinctDaysInAWeek() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let completingAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 18)))
        let completedToday = makeCompletedWorkout(completedAt: completingAt.addingTimeInterval(-3_600))
        let completedYesterday = makeCompletedWorkout(
            completedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: completingAt))
        )
        let completedEarlierThisWeek = makeCompletedWorkout(
            completedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: completingAt))
        )

        XCTAssertEqual(
            WorkoutSummaryView.projectedWorkoutStreak(
                completedWorkouts: [completedToday],
                completingAt: completingAt,
                calendar: calendar
            ),
            0
        )
        XCTAssertEqual(
            WorkoutSummaryView.projectedWorkoutStreak(
                completedWorkouts: [completedYesterday],
                completingAt: completingAt,
                calendar: calendar
            ),
            0
        )
        XCTAssertEqual(
            WorkoutSummaryView.projectedWorkoutStreak(
                completedWorkouts: [completedYesterday, completedEarlierThisWeek],
                completingAt: completingAt,
                calendar: calendar
            ),
            1
        )
    }

    @MainActor
    func testWorkoutSummaryUsesCompletedSetLogs() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first else {
            XCTFail("Expected selected week")
            return
        }
        let session = appState.addSession(to: week, day: "Saturday", name: "Test Workout")
        let exercise = TrainingExerciseCatalogItem(id: "test_press", name: "Test Press", bodyPart: "Chest", workoutCategory: "Push", defaultSets: 2, defaultReps: "5", symbolName: "dumbbell.fill", equipment: "Barbell")
        appState.addExercises([exercise], to: session)
        guard let prescription = appState.prescriptions(for: session).first else {
            XCTFail("Expected prescription")
            return
        }

        var firstSet = appState.addSetLog(to: prescription)
        firstSet.weight = 100
        firstSet.reps = 5
        firstSet.rpe = 8
        firstSet.isComplete = true
        appState.updateSetLog(firstSet)

        var secondSet = appState.addSetLog(to: prescription)
        secondSet.weight = 110
        secondSet.reps = 4
        secondSet.rpe = 9
        secondSet.isComplete = true
        appState.updateSetLog(secondSet)

        let summary = appState.workoutSummary(for: session)

        XCTAssertEqual(summary.completedExercises, 1)
        XCTAssertEqual(summary.totalSets, 2)
        XCTAssertEqual(summary.totalVolume, 940)
        XCTAssertEqual(summary.bestSet?.weight, 110)
    }

    @MainActor
    func testWorkoutSummaryNormalizesMixedRecordedUnits() {
        let repository = DemoRepository()
        let session = WorkoutSession(
            id: UUID(), weekID: UUID(), day: "Sunday", name: "Mixed units", order: 0, notes: ""
        )
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "barbell_bench_press", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 1, reps: "1", restSeconds: 120, order: 0, notes: ""
        )
        repository.workoutSessions = [session]
        repository.workoutPrescriptions = [prescription]
        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: prescription.id, performedAt: .now, setNumber: 1,
            weight: 100, reps: 1, rpe: nil, isWarmup: false, isComplete: true,
            workoutID: nil, recordedUnit: .kilograms
        )]

        let summary = repository.workoutSummary(for: session)

        XCTAssertEqual(summary.totalVolume, 220.46226218, accuracy: 0.001)
    }

    @MainActor
    func testWorkoutSummaryExcludesWarmupsAndTimedVolume() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first else {
            XCTFail("Expected selected week")
            return
        }
        let session = appState.addSession(to: week, day: "Sunday", name: "Summary Tracking Test")
        guard let bench = appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }),
              let timed = appState.trainingExerciseLibrary.first(where: { $0.id == "db_farmer_carry" }) else {
            XCTFail("Expected bench and timed exercises")
            return
        }
        appState.addExercises([bench, timed], to: session)
        let prescriptions = appState.prescriptions(for: session)
        guard let benchPrescription = prescriptions.first(where: { $0.exerciseID == bench.id }),
              let timedPrescription = prescriptions.first(where: { $0.exerciseID == timed.id }) else {
            XCTFail("Expected both prescriptions")
            return
        }

        var benchSet = appState.addSetLog(to: benchPrescription)
        benchSet.weight = 100
        benchSet.reps = 5
        benchSet.isComplete = true
        appState.updateSetLog(benchSet)

        var warmup = appState.addSetLog(to: benchPrescription)
        warmup.weight = 135
        warmup.reps = 3
        warmup.isWarmup = true
        warmup.isComplete = true
        appState.updateSetLog(warmup)

        var timedSet = appState.addSetLog(to: timedPrescription)
        timedSet.weight = 100
        timedSet.reps = 60
        timedSet.isComplete = true
        appState.updateSetLog(timedSet)

        let summary = appState.workoutSummary(for: session)

        XCTAssertEqual(summary.completedExercises, 2)
        XCTAssertEqual(summary.totalSets, 2)
        XCTAssertEqual(summary.totalVolume, 500)
        XCTAssertEqual(summary.bestSet?.id, benchSet.id)

    }

    func testWorkoutSummaryAchievementSetsExcludeWarmupsAndTimedExercises() {
        let workoutID = UUID()
        let benchID = UUID()
        let timedID = UUID()
        let benchSetID = UUID()
        let warmupID = UUID()
        let timedSetID = UUID()
        let workout = ActiveWorkoutState(
            id: workoutID,
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            sourceWeekID: nil,
            name: "Summary tracking test",
            dayLabel: "Sunday",
            startedAt: .now,
            pausedAt: nil,
            accumulatedPausedTime: 0,
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [
                WorkoutExerciseSnapshot(
                    id: benchID, sourcePrescriptionID: nil, exerciseID: "bench", exerciseName: "Bench",
                    bodyPart: "Chest", equipment: "Barbell", targetSets: 1, targetReps: "5", restSeconds: 120,
                    order: 0, notes: "", rankingExerciseID: "bench", trackingType: "Weight + Reps"
                ),
                WorkoutExerciseSnapshot(
                    id: timedID, sourcePrescriptionID: nil, exerciseID: "farmers_carry", exerciseName: "Carry",
                    bodyPart: "Full Body", equipment: "Dumbbell", targetSets: 1, targetReps: "60", restSeconds: 60,
                    order: 1, notes: "", rankingExerciseID: nil, trackingType: "Weight + Time"
                )
            ],
            automaticRestTimerEnabled: false,
            restTimerEndsAt: nil,
            restTimerExerciseID: nil
        )
        let logs = [
            WorkoutSetLog(
                id: benchSetID, prescriptionID: benchID, performedAt: .now, setNumber: 1,
                weight: 100, reps: 5, rpe: nil, isWarmup: false, isComplete: true, workoutID: workoutID
            ),
            WorkoutSetLog(
                id: warmupID, prescriptionID: benchID, performedAt: .now, setNumber: 2,
                weight: 135, reps: 3, rpe: nil, isWarmup: true, isComplete: true, workoutID: workoutID
            ),
            WorkoutSetLog(
                id: timedSetID, prescriptionID: timedID, performedAt: .now, setNumber: 1,
                weight: 100, reps: 60, rpe: nil, isWarmup: false, isComplete: true, workoutID: workoutID
            )
        ]

        XCTAssertEqual(
            WorkoutSummaryView.achievementWorkingSets(workout: workout, logs: logs, catalog: []).map(\.id),
            [benchSetID]
        )
    }

    func testRepeatedWorkoutSummaryAchievementSetPreparationPerformance() {
        let workoutID = UUID()
        let exercises = (0..<40).map { index in
            WorkoutExerciseSnapshot(
                id: UUID(), sourcePrescriptionID: nil, exerciseID: "exercise_\(index)",
                exerciseName: "Exercise \(index)", bodyPart: "Full Body", equipment: "Barbell",
                targetSets: 10, targetReps: "5", restSeconds: 120, order: index, notes: "",
                rankingExerciseID: nil, trackingType: index.isMultiple(of: 5) ? "Weight + Time" : nil
            )
        }
        let workout = ActiveWorkoutState(
            id: workoutID, source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            sourceWeekID: nil, name: "Summary performance test", dayLabel: "Sunday", startedAt: .now,
            pausedAt: nil, accumulatedPausedTime: 0, gymID: nil, bodyweight: nil, unit: .pounds,
            exercises: exercises, automaticRestTimerEnabled: false, restTimerEndsAt: nil,
            restTimerExerciseID: nil
        )
        let logs = (0..<5_000).map { index in
            WorkoutSetLog(
                id: UUID(), prescriptionID: exercises[index % exercises.count].id, performedAt: .now,
                setNumber: 1, weight: 100, reps: 5, rpe: nil, isWarmup: false,
                isComplete: true, workoutID: workoutID
            )
        }
        let catalog = (0..<5_000).map { index in
            TrainingExerciseCatalogItem(
                id: "exercise_\(index)", name: "Exercise \(index)", bodyPart: "Full Body",
                workoutCategory: "Strength", defaultSets: 3, defaultReps: "5", symbolName: "dumbbell.fill"
            )
        }
        XCTAssertEqual(
            WorkoutSummaryView.achievementWorkingSets(workout: workout, logs: logs, catalog: catalog).count,
            4_000
        )

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = WorkoutSummaryView.achievementWorkingSets(workout: workout, logs: logs, catalog: catalog)
            }
        }
    }

    func testWorkoutSummaryDoesNotRepeatPreviouslyEarnedMilestonesWhenUnlockStorageIsEmpty() {
        XCTAssertEqual(
            WorkoutSummaryView.newlyUnlockedTitles(
                projected: ["First Workout", "2 Workouts", "3 Workouts"],
                alreadyEarned: ["First Workout", "2 Workouts", "3 Workouts"]
            ),
            []
        )
        XCTAssertEqual(
            WorkoutSummaryView.newlyUnlockedTitles(
                projected: ["First Workout", "2 Workouts", "3 Workouts", "5 Workouts"],
                alreadyEarned: ["First Workout", "2 Workouts", "3 Workouts"]
            ),
            ["5 Workouts"]
        )
    }

    @MainActor
    func testRecentProgressExercisesRequireCompletedWorkingSets() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        let older = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400))
        var recent = makeCompletedWorkout(completedAt: now)
        recent.exercises[0].exerciseID = "bodyweight_push_up"
        var skipped = recent.exercises[0]
        skipped.id = UUID()
        skipped.exerciseID = "bodyweight_squat"
        recent.exercises.append(skipped)
        var warmupOnly = makeCompletedWorkout(completedAt: now)
        warmupOnly.exercises[0].exerciseID = "barbell_overhead_press"
        warmupOnly.sets[0].isWarmup = true
        repository.completedWorkouts = [older, warmupOnly, recent]
        let store = TrainingProgressStore(repository: repository)
        XCTAssertEqual(store.recentExerciseIDs(limit: 3), ["bodyweight_push_up", "barbell_bench_press"])
        XCTAssertEqual(store.recentExerciseIDs(limit: 1), ["bodyweight_push_up"])
        XCTAssertTrue(store.recentExerciseIDs(limit: 0).isEmpty)
    }

    @MainActor
    func testRecentExerciseTrendUsesTwoEligibleDays() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Calendar.current.startOfDay(for: Date.now).addingTimeInterval(3_600)
        var previous = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400 * 2))
        previous.sets[0].recordedUnit = .kilograms
        previous.sets[0].weight = 100
        var latest = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400))
        latest.sets[0].recordedUnit = .pounds
        latest.sets[0].weight = RankingCalculator.kilogramsToPounds(110)
        var sameDay = makeCompletedWorkout(completedAt: latest.completedAt.addingTimeInterval(3_600))
        sameDay.sets[0].weight = 100
        var highReps = makeCompletedWorkout(completedAt: now)
        highReps.sets[0].reps = 20
        let future = makeCompletedWorkout(completedAt: now.addingTimeInterval(86_400))
        var warmup = makeCompletedWorkout(completedAt: now)
        warmup.sets[0].isWarmup = true
        repository.completedWorkouts = [future, highReps, warmup, latest, sameDay, previous]
        let store = TrainingProgressStore(repository: repository)
        let points = store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now)
        XCTAssertEqual(points.map(\.workoutID), [previous.id, latest.id])
        XCTAssertEqual(ExerciseProgressSeries.estimatedOneRepMax(try XCTUnwrap(points.last)) / ExerciseProgressSeries.estimatedOneRepMax(try XCTUnwrap(points.first)), 1.1, accuracy: 0.001)

        let boundaryDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now)))
        let boundary = makeCompletedWorkout(completedAt: boundaryDate)
        let outside = makeCompletedWorkout(completedAt: boundaryDate.addingTimeInterval(-1))
        let middle = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400 * 10))
        repository.completedWorkouts += [outside, boundary, middle]
        let month = store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now, days: 30)
        XCTAssertEqual(month.map(\.workoutID), [boundary.id, middle.id, previous.id, latest.id])
        XCTAssertEqual(month.last?.weight ?? 0, 110, accuracy: 0.001)
        XCTAssertEqual(month.last?.reps, latest.sets[0].reps)
        let recapInterval = DateInterval(start: Calendar.current.startOfDay(for: previous.completedAt), end: now)
        let recapTrend = try XCTUnwrap(store.recapExerciseTrends(in: recapInterval).first { $0.exercise.id == "barbell_bench_press" })
        XCTAssertEqual(recapTrend.points.map(\.workoutID), [previous.id, latest.id])
        let singleDay = DateInterval(start: Calendar.current.startOfDay(for: latest.completedAt), end: now)
        XCTAssertFalse(store.recapExerciseTrends(in: singleDay).contains { $0.exercise.id == "barbell_bench_press" })

        repository.completedWorkouts = [latest]
        XCTAssertEqual(store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now).count, 1)
        repository.completedWorkouts = []
        XCTAssertTrue(store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now).isEmpty)
    }

    @MainActor
    func testExerciseTrendCanCompareOnlyWorkoutsFromAProgramSinceItsStart() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Calendar.current.startOfDay(for: .now).addingTimeInterval(3_600)
        let planID = UUID()
        var before = makeCompletedWorkout(completedAt: now.addingTimeInterval(-3 * 86_400))
        before.sourcePlanID = planID
        var first = makeCompletedWorkout(completedAt: now.addingTimeInterval(-2 * 86_400))
        first.sourcePlanID = planID
        var latest = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400))
        latest.sourcePlanID = planID
        var otherPlan = makeCompletedWorkout(completedAt: latest.completedAt.addingTimeInterval(60))
        otherPlan.sourcePlanID = UUID()
        otherPlan.sets[0].weight = 1_000
        repository.completedWorkouts = [before, first, latest, otherPlan]

        let store = TrainingProgressStore(repository: repository)
        let points = store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now, since: first.completedAt, planID: planID)
        XCTAssertEqual(points.map(\.workoutID), [first.id, latest.id])
        let allWorkouts = store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: now, since: first.completedAt)
        XCTAssertEqual(allWorkouts.map(\.workoutID), [first.id, otherPlan.id])
    }

    @MainActor
    func testRecentExerciseTrendUsesRepetitionsForBodyweight() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        var previous = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400))
        previous.exercises[0].exerciseID = "bodyweight_push_up"
        previous.exercises[0].trackingType = "Bodyweight Reps"
        previous.sets[0].reps = 10
        var latest = makeCompletedWorkout(completedAt: now)
        latest.exercises[0].exerciseID = "bodyweight_push_up"
        latest.exercises[0].trackingType = "Bodyweight Reps"
        latest.sets[0].reps = 12
        repository.completedWorkouts = [latest, previous]
        let points = TrainingProgressStore(repository: repository).recentExerciseTrend(for: "bodyweight_push_up", referenceDate: now)
        XCTAssertEqual(points.map(\.reps), [10, 12])
        XCTAssertEqual(points.map(\.weight), [0, 0])
    }

    func testWorkoutCalendarUsesCanonicalVolumeAndSelectedDates() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        var weighted = makeCompletedWorkout(completedAt: now)
        weighted.sets[0].recordedUnit = .kilograms
        weighted.sets[0].weight = 100
        var timed = makeCompletedWorkout(completedAt: now)
        timed.exercises[0].trackingType = "Weight + Time"
        timed.sets[0].reps = 60
        var assisted = makeCompletedWorkout(completedAt: now)
        assisted.exercises[0].trackingType = "Assisted Bodyweight"
        var warmup = makeCompletedWorkout(completedAt: now)
        warmup.sets[0].isWarmup = true
        let older = makeCompletedWorkout(completedAt: now.addingTimeInterval(-86_400 * 40))
        let future = makeCompletedWorkout(completedAt: now.addingTimeInterval(86_400))
        let workouts = [weighted, timed, assisted, warmup, older, future]
        let volume = WorkoutHistoryCalendarData.dailyVolume(workouts: workouts, startDate: now.addingTimeInterval(-86_400 * 30), endDate: now, catalog: MockData.trainingExerciseLibrary)
        XCTAssertEqual(volume.count, 1)
        XCTAssertEqual(try XCTUnwrap(volume.values.first), 500, accuracy: 0.001)
        XCTAssertTrue(WorkoutHistoryCalendarData.dailyVolume(workouts: [], startDate: now, endDate: now, catalog: []).isEmpty)
    }

    func testCompletedWorkoutVolumeNormalizesMixedRecordedUnits() {
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.unit = .kilograms
        workout.sets[0].recordedUnit = .pounds
        workout.sets[0].weight = 220.46226218

        XCTAssertEqual(workout.totalVolume(in: .kilograms, catalog: MockData.trainingExerciseLibrary), 500, accuracy: 0.001)
    }

    func testWorkoutVolumeRecordIgnoresEquivalentMixedUnitsAndSmallNoise() {
        let completion = Date.now
        var prior = makeCompletedWorkout(completedAt: completion.addingTimeInterval(-60))
        prior.sets[0].weight = 225
        prior.sets[0].reps = 3
        var metricSet = prior.sets[0]
        metricSet.weight = 100
        metricSet.reps = 1
        metricSet.recordedUnit = .kilograms
        prior.sets.append(metricSet)
        var equivalent = prior.sets[0]
        equivalent.weight = RankingCalculator.poundsToKilograms(225)
        equivalent.recordedUnit = .kilograms

        func record(for weight: Double) -> WorkoutPRDetector.VolumeRecord? {
            metricSet.weight = weight
            return WorkoutPRDetector.volumeRecord(
                workingSets: [metricSet, equivalent], history: [prior], excluding: UUID(),
                before: completion, catalog: MockData.trainingExerciseLibrary
            )
        }
        XCTAssertNil(record(for: 100))
        XCTAssertNil(record(for: 100.01))
        let fractionalRecord = record(for: 100.02)
        XCTAssertNotNil(fractionalRecord)
        XCTAssertEqual((fractionalRecord?.currentKilograms ?? 0) - (fractionalRecord?.previousKilograms ?? 0),
                       0.02, accuracy: 0.000_001)
    }

    @MainActor
    func testWorkoutVolumeRecordUsesEarlierWeightedWorkingSetsOnly() throws {
        let completion = Date.now
        var prior = makeCompletedWorkout(completedAt: completion.addingTimeInterval(-60))
        prior.sets[0].weight = 100
        prior.sets[0].reps = 5
        let active = try XCTUnwrap(DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
            .startFreestyleWorkout(name: "Volume test", gymID: nil, bodyweight: nil, unit: .pounds))
        var workout = active
        var timedExercise = prior.exercises[0]
        timedExercise.id = UUID()
        timedExercise.trackingType = ExerciseTrackingKind.weightTime.rawValue
        workout.exercises = [prior.exercises[0], timedExercise]
        var workingSet = prior.sets[0]
        workingSet.workoutID = workout.id
        workingSet.weight = 110
        var warmUp = workingSet
        warmUp.isWarmup = true
        var timedSet = workingSet
        timedSet.prescriptionID = timedExercise.id
        let workingSets = WorkoutSummaryView.achievementWorkingSets(
            workout: workout, logs: [warmUp, workingSet, timedSet], catalog: MockData.trainingExerciseLibrary
        )
        var sameTime = makeCompletedWorkout(completedAt: completion)
        sameTime.sets[0].weight = 1_000
        var later = sameTime
        later.id = UUID()
        later.completedAt = completion.addingTimeInterval(60)
        var excluded = sameTime
        excluded.id = workout.id
        excluded.completedAt = prior.completedAt

        XCTAssertNil(WorkoutPRDetector.volumeRecord(
            workingSets: workingSets, history: [sameTime, later, excluded],
            excluding: workout.id, before: completion, catalog: MockData.trainingExerciseLibrary
        ))
        let record = try XCTUnwrap(WorkoutPRDetector.volumeRecord(
            workingSets: workingSets, history: [sameTime, prior, later, excluded],
            excluding: workout.id, before: completion, catalog: MockData.trainingExerciseLibrary
        ))
        XCTAssertEqual(record.previousKilograms, RankingCalculator.poundsToKilograms(100) * 5, accuracy: 0.000_001)
        XCTAssertEqual(record.currentKilograms, RankingCalculator.poundsToKilograms(110) * 5, accuracy: 0.000_001)
    }

    @MainActor
    func testStartingFreestyleSessionAddsWorkoutToActiveWeek() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first else {
            XCTFail("Expected selected week")
            return
        }
        let initialCount = appState.sessions(for: week).count

        let session = appState.startFreestyleSession(in: week)

        XCTAssertEqual(session.name, "Freestyle Workout")
        XCTAssertEqual(appState.sessions(for: week).count, initialCount + 1)
        XCTAssertTrue(appState.sessions(for: week).contains { $0.id == session.id })
    }

    @MainActor
    func testFreestyleSessionCanReceiveExercisesImmediately() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first,
              let exercise = appState.trainingExerciseLibrary.first else {
            XCTFail("Expected seeded week and exercise")
            return
        }

        let session = appState.startFreestyleSession(in: week)
        appState.addExercises([exercise], to: session)

        XCTAssertEqual(appState.prescriptions(for: session).count, 1)
        XCTAssertEqual(appState.prescriptions(for: session).first?.exerciseName, exercise.name)
    }

    @MainActor
    func testActiveSetLogsStartBlankWhenHistoryExists() {
        let appState = makePlannedAppState()
        guard let week = appState.selectedPlanWeeks.first,
              let session = appState.sessions(for: week).first,
              let prescription = appState.prescriptions(for: session).first else {
            XCTFail("Expected seeded prescription")
            return
        }
        appState.repository.workoutSetLogs.append(WorkoutSetLog(
            id: UUID(),
            prescriptionID: prescription.id,
            performedAt: Date().addingTimeInterval(-24 * 60 * 60),
            setNumber: 1,
            weight: 100,
            reps: 8,
            rpe: 7,
            isWarmup: false,
            isComplete: true,
            workoutID: nil
        ))
        XCTAssertFalse(appState.setLogs(for: prescription).isEmpty)

        let activeLog = appState.addSetLog(to: prescription)

        XCTAssertEqual(activeLog.setNumber, 1)
        XCTAssertNil(activeLog.weight)
        XCTAssertNil(activeLog.reps)
        XCTAssertEqual(appState.activeSetLogs(for: prescription).count, 1)
    }

    func testProfileLiftVideoLibraryShowsOnlyPlayableVisibleAthleteVideos() {
        let athleteID = UUID()
        let visitorID = UUID()
        let otherAthleteID = UUID()
        let publicVideo = makeLift(userID: athleteID, weight: 585, hasVideo: true)
        let privateVideo = makeLift(userID: athleteID, weight: 600, hasVideo: true, visibility: .privateLift)
        let noVideo = makeLift(userID: athleteID, weight: 610)
        let otherVideo = makeLift(userID: otherAthleteID, weight: 700, hasVideo: true)
        var underReview = makeLift(userID: athleteID, weight: 620, hasVideo: true)
        underReview.moderationStatus = .underReview
        let lifts = [noVideo, privateVideo, publicVideo, otherVideo, underReview]

        XCTAssertEqual(
            ProfileLiftVideoLibrary.visibleLifts(for: athleteID, viewerID: visitorID, allLifts: lifts).map(\.id),
            [publicVideo.id]
        )
        XCTAssertEqual(
            Set(ProfileLiftVideoLibrary.visibleLifts(for: athleteID, viewerID: athleteID, allLifts: lifts).map(\.id)),
            Set([publicVideo.id, privateVideo.id, underReview.id])
        )
    }

    @MainActor
    func testPrivateProfileDoesNotExposeLiftsToVisitors() async {
        let athleteID = UUID()
        let visitorID = UUID()
        var athlete = makeProfile(id: athleteID, username: "private_lifter")
        athlete.profileAudience = .privateProfile
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.profiles = [athlete, makeProfile(id: visitorID, username: "visitor")]
        repository.lifts = [makeLift(userID: athleteID, weight: 500)]
        let store = CompetitionStore(repository: repository)

        let visible = await store.visibleProfileLifts(
            for: athleteID,
            viewerID: visitorID,
            includeLiftsWithoutVideo: true
        )

        XCTAssertTrue(visible.isEmpty)
    }

    @MainActor
    func testProfileAudienceResolverHonorsPublicGymFriendsAndPrivate() {
        let athleteID = UUID()
        let gymVisitorID = UUID()
        let otherVisitorID = UUID()
        let gymID = UUID()
        var athlete = makeProfile(id: athleteID, username: "audience_lifter")
        athlete.primaryGymID = gymID
        athlete.profileAudience = .gym
        var gymVisitor = makeProfile(id: gymVisitorID, username: "gym_visitor")
        gymVisitor.primaryGymID = gymID
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.profiles = [athlete, gymVisitor, makeProfile(id: otherVisitorID, username: "other_visitor")]
        let store = CompetitionStore(repository: repository)

        XCTAssertTrue(store.canViewProfile(athlete, viewerID: gymVisitorID))
        XCTAssertFalse(store.canViewProfile(athlete, viewerID: otherVisitorID))

        athlete.profileAudience = .friends
        XCTAssertFalse(store.canViewProfile(athlete, viewerID: gymVisitorID))
        athlete.profileAudience = .privateProfile
        XCTAssertFalse(store.canViewProfile(athlete, viewerID: gymVisitorID))
        athlete.profileAudience = .publicProfile
        XCTAssertTrue(store.canViewProfile(athlete, viewerID: otherVisitorID))
    }

    @MainActor
    func testRepeatedProfileLiftPreparationPerformance() async {
        let athleteID = UUID()
        let viewerID = UUID()
        let otherAthleteIDs = (0..<20).map { _ in UUID() }
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let lifts = (0..<25_000).map { index -> LiftSubmission in
            let userID = index.isMultiple(of: 5)
                ? athleteID
                : otherAthleteIDs[index % otherAthleteIDs.count]
            var lift = makeLift(userID: userID, weight: Double(200 + index % 500))
            lift.performedAt = referenceDate.addingTimeInterval(-Double((index * 7_919) % 25_000))
            return lift
        }
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.lifts = lifts
        let store = CompetitionStore(repository: repository)
        _ = await store.visibleProfileLifts(
            for: athleteID,
            viewerID: viewerID,
            includeLiftsWithoutVideo: true
        )
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = store.cachedVisibleProfileLifts(
                    for: athleteID,
                    viewerID: viewerID,
                    includeLiftsWithoutVideo: true
                )
            }
        }
    }

    @MainActor
    func testVisitorProfileLoadsAthleteSubmissionsOutsideTheGlobalFeed() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let athleteID = UUID()
        let unrelated = makeLift(userID: repository.currentProfile.id, weight: 225)
        let remoteLift = makeLift(userID: athleteID, weight: 315)
        repository.lifts = [unrelated]
        let service = ToggleLiftService(submissions: [remoteLift])
        let store = CompetitionStore(repository: repository, liftService: service)

        try await store.refreshProfileSubmissions(for: athleteID)
        XCTAssertEqual(service.requestedProfileID, athleteID)
        XCTAssertEqual(Set(repository.lifts.map(\.id)), Set([remoteLift.id, unrelated.id]))
        let visible = await store.visibleProfileLifts(for: athleteID, viewerID: repository.currentProfile.id, includeLiftsWithoutVideo: true)
        XCTAssertEqual(visible.map(\.id), [remoteLift.id])

        service.shouldFail = true
        do {
            try await store.refreshProfileSubmissions(for: athleteID)
            XCTFail("Profile loading errors must reach the caller")
        } catch {
            XCTAssertEqual(Set(repository.lifts.map(\.id)), Set([remoteLift.id, unrelated.id]))
        }
    }

    @MainActor
    func testProfileLiftPreparationCacheInvalidatesWhenLiftsChange() async {
        let athleteID = UUID()
        let visitorID = UUID()
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let initialLift = makeLift(userID: athleteID, weight: 400)
        repository.lifts = [initialLift]
        let store = CompetitionStore(repository: repository)

        let initial = await store.visibleProfileLifts(
            for: athleteID,
            viewerID: visitorID,
            includeLiftsWithoutVideo: true
        )
        XCTAssertEqual(initial.map(\.id), [initialLift.id])

        var newerLift = makeLift(userID: athleteID, weight: 500)
        newerLift.performedAt = initialLift.performedAt.addingTimeInterval(60)
        repository.lifts.append(newerLift)

        let updated = await store.visibleProfileLifts(
            for: athleteID,
            viewerID: visitorID,
            includeLiftsWithoutVideo: true
        )
        XCTAssertEqual(updated.map(\.id), [newerLift.id, initialLift.id])
    }

    func testRepeatedProfileLiftSummaryPerformance() {
        let athleteID = UUID()
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let lifts = (0..<5_000).map { index -> LiftSubmission in
            let exerciseID = ["bench", "squat", "deadlift"][index % 3]
            var lift = makeLift(
                userID: athleteID,
                weight: Double(200 + index % 500),
                exerciseID: exerciseID
            )
            lift.performedAt = referenceDate.addingTimeInterval(-Double((index * 3_571) % 5_000))
            return lift
        }
        let presentation = ProfileLiftPresentation(profileID: athleteID, lifts: lifts)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = presentation.threeLiftTotalPounds
                _ = presentation.bestSubmittedOneRepMaxByExerciseID["bench"]
                _ = presentation.bestSubmittedOneRepMaxByExerciseID["squat"]
                _ = presentation.bestSubmittedOneRepMaxByExerciseID["deadlift"]
                _ = presentation.chartLifts
                _ = presentation.bestSubmittedLift
                _ = presentation.latestSubmittedLift
            }
        }
    }

    func testProfileLiftPresentationUsesSubmittedOneRepMaxValues() {
        let athleteID = UUID()
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var lifts = [
            makeLift(userID: athleteID, weight: 315, exerciseID: "bench"),
            makeLift(userID: athleteID, weight: 405, exerciseID: "squat"),
            makeLift(userID: athleteID, weight: 495, exerciseID: "deadlift")
        ]
        for index in lifts.indices {
            lifts[index].performedAt = referenceDate.addingTimeInterval(Double(index * 60))
        }

        let presentation = ProfileLiftPresentation(profileID: athleteID, lifts: lifts)

        XCTAssertEqual(
            presentation.threeLiftTotalPounds,
            RankingCalculator.totalForUser(athleteID, lifts: lifts),
            accuracy: 0.001
        )
        for exerciseID in ["bench", "squat", "deadlift"] {
            XCTAssertEqual(
                presentation.bestSubmittedOneRepMaxByExerciseID[exerciseID],
                RankingCalculator.bestSubmittedLift(exerciseID: exerciseID, repetitions: 1, submissions: lifts)
                    .map { RankingCalculator.kilogramsToPounds($0.normalizedWeightKilograms) }
            )
        }
        XCTAssertEqual(
            presentation.chartLifts.map(\.id),
            lifts.filter { $0.exerciseID == "deadlift" }.map(\.id)
        )
        XCTAssertEqual(
            presentation.bestSubmittedLift?.id,
            lifts.max { $0.estimatedOneRepMax < $1.estimatedOneRepMax }?.id
        )
        XCTAssertEqual(
            presentation.latestSubmittedLift?.id,
            lifts.max { $0.performedAt < $1.performedAt }?.id
        )
    }

    @MainActor
    func testLiftAwardsRefreshForCurrentUserLoggedLiftOnly() {
        let repository = DemoRepository()
        repository.lifts = []
        repository.achievementUnlocks = []
        let currentUserID = repository.currentProfile.id
        repository.lifts = [makeLift(userID: UUID(), weight: 225, exerciseID: "bench")]

        repository.refreshAchievementUnlocks(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title == "First Lift Logged" })

        repository.addLift(makeLift(userID: currentUserID, weight: 225, exerciseID: "bench"))

        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "First Lift Logged" })
        XCTAssertEqual(
            RankingCalculator.bestLift(exerciseID: "bench", submissions: repository.lifts.filter { $0.userID == currentUserID })?.weight,
            225
        )
    }

    @MainActor
    func testBodyweightAwardsRequireKnownWeightAndQualifyingLift() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.lifts = []
        repository.completedWorkouts = []
        repository.achievementUnlocks = []
        repository.currentProfile.bodyweightPounds = 0
        repository.refreshAchievementUnlocks()
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title.contains("Bodyweight ") })

        repository.currentProfile.bodyweightPounds = 200
        repository.refreshAchievementUnlocks()
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title == "Bodyweight Bench" })

        var rejected = makeLift(userID: repository.currentProfile.id, weight: 225, exerciseID: "bench")
        rejected.moderationStatus = .rejected
        repository.lifts = [rejected]
        repository.refreshAchievementUnlocks()
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title == "Bodyweight Bench" })

        repository.lifts = [makeLift(userID: repository.currentProfile.id, weight: 225, exerciseID: "bench")]
        repository.refreshAchievementUnlocks()
        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "Bodyweight Bench" })
    }

    @MainActor
    func testRivalAwardsUseTheSameSubmissionPerformancesAsCurrentTier() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        repository.achievementUnlocks = []
        repository.currentProfile.bodyweightPounds = 200
        repository.lifts = [
            makeLift(userID: repository.currentProfile.id, weight: 225, exerciseID: "bench"),
            makeLift(userID: repository.currentProfile.id, weight: 315, exerciseID: "squat"),
            makeLift(userID: repository.currentProfile.id, weight: 405, exerciseID: "deadlift")
        ]
        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        let tier = appState.strengthTierSummary.overallTier
        XCTAssertNotEqual(tier, .unranked)
        repository.refreshAchievementUnlocks()
        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "\(tier.label) Rival" })
        let earned = repository.achievementUnlocks

        repository.lifts = []
        repository.refreshAchievementUnlocks()
        XCTAssertEqual(appState.strengthTierSummary.overallTier, .unranked)
        XCTAssertEqual(repository.achievementUnlocks, earned)
    }

    @MainActor
    func testAchievementRefreshSkipsUnchangedPublish() {
        let repository = DemoRepository()
        repository.lifts = []
        repository.achievementUnlocks = []
        var publishCount = 0
        let cancellable = repository.$achievementUnlocks.dropFirst().sink { _ in
            publishCount += 1
        }

        repository.addLift(makeLift(userID: repository.currentProfile.id, weight: 225, exerciseID: "bench"))
        XCTAssertEqual(publishCount, 1)

        repository.refreshAchievementUnlocks(now: Date(timeIntervalSince1970: 1_800_000_100))

        XCTAssertEqual(publishCount, 1)
        cancellable.cancel()
    }

    @MainActor
    func testAchievementRefreshPreservesPreviouslyUnlockedAwards() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.lifts = []
        repository.completedWorkouts = []
        repository.achievementUnlocks = [
            AchievementUnlock(id: "first-workout", title: "First Workout", unlockedAt: .now)
        ]

        repository.refreshAchievementUnlocks()

        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "First Workout" })
    }

    @MainActor
    func testBlankRestoredAccountDoesNotInheritAchievementUnlocks() {
        let bootstrapPersistence = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrapPersistence)
        guard var snapshot = bootstrapPersistence.snapshot else {
            XCTFail("Expected the repository to persist an initial snapshot")
            return
        }
        snapshot.achievementUnlocks = [
            AchievementUnlock(id: "first-workout", title: "First Workout", unlockedAt: .now)
        ]

        let repository = DemoRepository(
            workoutPersistenceStore: InMemoryWorkoutPersistenceStore(snapshot: snapshot)
        )

        XCTAssertTrue(repository.achievementUnlocks.isEmpty)
    }

    @MainActor
    func testInitialProductionRefreshPreservesPersistedAchievementUnlocks() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let unlock = AchievementUnlock(
            id: "first-workout",
            title: "First Workout",
            unlockedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        repository.achievementUnlocks = [unlock]
        let store = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository)
        )

        await store.refreshProductionData()

        XCTAssertEqual(repository.achievementUnlocks, [unlock])
    }

    @MainActor
    func testVolumeAwardsNormalizeRecordedUnitsToKilograms() {
        let poundsRepository = DemoRepository()
        var poundsWorkout = makeCompletedWorkout(completedAt: .now)
        poundsWorkout.sets[0].weight = 220.46226218
        poundsWorkout.sets[0].reps = 100
        poundsRepository.completedWorkouts = [poundsWorkout]

        let kilogramsRepository = DemoRepository()
        var kilogramsWorkout = makeCompletedWorkout(completedAt: .now)
        kilogramsWorkout.sets[0].weight = 100
        kilogramsWorkout.sets[0].reps = 100
        kilogramsWorkout.sets[0].recordedUnit = .kilograms
        kilogramsRepository.completedWorkouts = [kilogramsWorkout]

        XCTAssertEqual(
            poundsRepository.computedStatistics().lifetimeWorkingSetVolume,
            kilogramsRepository.computedStatistics().lifetimeWorkingSetVolume,
            accuracy: 0.001
        )

        poundsRepository.refreshAchievementUnlocks()
        XCTAssertTrue(poundsRepository.achievementUnlocks.contains { $0.title == "10,000 kg Lifted Volume" })
    }

    @MainActor
    func testCompetitionPRCountUsesTheBestSetSeenSoFar() {
        let repository = DemoRepository()
        repository.lifts = []
        let weights = [200.0, 225.0, 250.0]
        repository.completedWorkouts = weights.enumerated().map { index, weight in
            var workout = makeCompletedWorkout(
                completedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 86_400)
            )
            workout.sets[0].weight = weight
            workout.sets[0].reps = 1
            return workout
        }

        XCTAssertEqual(repository.computedStatistics().prCount, weights.count)
    }

    @MainActor
    func testWorkoutPRLifetimeCountMatchesFinishRecordsAndPreservesEarnedAwards() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.lifts = []
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let prior = makeExerciseHistoryWorkout(completedAt: start, unit: .pounds, sets: [(210, 8, false, true)])
        let weaker = makeExerciseHistoryWorkout(completedAt: start.addingTimeInterval(60), unit: .pounds, sets: [(205, 5, false, true)])
        var current = makeExerciseHistoryWorkout(
            completedAt: start.addingTimeInterval(120), unit: .pounds,
            sets: [(215, 5, false, true), (225, 5, false, true), (225, 5, false, true), (220, 3, false, true),
                   (999, 5, true, true), (999, 5, false, false), (.infinity, 5, false, true),
                   (999, 0, false, true), (0, 5, false, true)]
        )
        var timedExercise = current.exercises[0]
        timedExercise.id = UUID()
        timedExercise.trackingType = "Time"
        current.exercises.append(timedExercise)
        var timedSet = current.sets[0]
        timedSet.id = UUID()
        timedSet.prescriptionID = timedExercise.id
        timedSet.weight = 999
        current.sets.append(timedSet)
        let equal = makeExerciseHistoryWorkout(
            completedAt: start.addingTimeInterval(180), unit: .kilograms,
            sets: [(RankingCalculator.poundsToKilograms(225), 5, false, true)]
        )
        let workouts = [prior, weaker, current, equal]
        for (index, expectedCount) in [1, 0, 2, 0].enumerated() {
            let workout = workouts[index]
            let before = repository.computedStatistics().prCount
            let candidates = WorkoutPRDetector.candidates(
                workoutID: workout.id, exercises: workout.exercises, sets: workout.sets,
                existingLifts: [], completedWorkouts: repository.completedWorkouts,
                excludingCompletedWorkoutID: workout.id, before: workout.completedAt
            )
            XCTAssertEqual(candidates.count, expectedCount)
            if workout.id == current.id {
                XCTAssertEqual(candidates.first { $0.repetitions == 5 }?.setID, current.sets[1].id)
            }
            repository.completedWorkouts.insert(workout, at: 0)
            XCTAssertEqual(repository.computedStatistics().prCount - before, candidates.count)
        }

        let earned = AchievementUnlock(id: "5-prs", title: "5 PRs", unlockedAt: start)
        repository.achievementUnlocks = [earned]
        repository.refreshAchievementUnlocks(now: start.addingTimeInterval(240))
        XCTAssertEqual(repository.computedStatistics().prCount, 3)
        XCTAssertEqual(repository.achievementUnlocks.first { $0.title == earned.title }, earned)
    }

    func testWorkoutPRHistoryUsesSubmissionAvailabilityAndLinkedWorkoutDates() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let userID = UUID()
        var first = makeCompletedWorkout(completedAt: start)
        let second = makeExerciseHistoryWorkout(
            completedAt: start.addingTimeInterval(100), unit: .pounds, sets: [(240, 5, false, true)]
        )
        let third = makeExerciseHistoryWorkout(
            completedAt: start.addingTimeInterval(200), unit: .pounds, sets: [(255, 5, false, true)]
        )
        var linked = makeLift(userID: userID, weight: 225, exerciseID: "bench", repetitions: 5)
        linked.createdAt = start.addingTimeInterval(-60)
        linked.performedAt = linked.createdAt
        first.linkedSubmissionIDs = [linked.id]
        var submittedLater = makeLift(userID: userID, weight: 250, exerciseID: "bench", repetitions: 8)
        submittedLater.performedAt = start.addingTimeInterval(-30)
        submittedLater.createdAt = start.addingTimeInterval(50)
        var performedLater = makeLift(userID: userID, weight: 260, exerciseID: "bench", repetitions: 8)
        performedLater.createdAt = start.addingTimeInterval(-30)
        performedLater.performedAt = start.addingTimeInterval(150)
        let lifts = [performedLater, linked, submittedLater]
        let workouts = [third, first, second]

        for (workout, baseline) in [(first, nil), (second, 250.0), (third, 260.0)] as [(CompletedWorkout, Double?)] {
            let candidates = WorkoutPRDetector.candidates(
                workoutID: workout.id, exercises: workout.exercises, sets: workout.sets,
                existingLifts: lifts, completedWorkouts: workouts,
                excludingCompletedWorkoutID: workout.id, before: workout.completedAt
            )
            XCTAssertEqual(candidates.count, baseline == nil ? 1 : 0)
            if baseline == nil { XCTAssertNil(candidates.first?.previousBestKilograms) }
        }
        XCTAssertEqual(WorkoutPRDetector.completedRecordCount(workouts: workouts, existingLifts: lifts), 1)
    }

    func testWorkoutPRsAtTheSameCompletionTimeSharePriorBenchmarks() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = makeExerciseHistoryWorkout(completedAt: date, unit: .pounds, sets: [(210, 5, false, true)])
        let second = makeExerciseHistoryWorkout(completedAt: date, unit: .pounds, sets: [(200, 5, false, true)])
        let later = makeExerciseHistoryWorkout(
            completedAt: date.addingTimeInterval(60), unit: .pounds, sets: [(205, 5, false, true)]
        )
        XCTAssertEqual(WorkoutPRDetector.completedRecordCount(workouts: [first, later, second], existingLifts: []), 2)
        XCTAssertEqual(WorkoutPRDetector.completedRecordCount(workouts: [second, first, later], existingLifts: []), 2)
        XCTAssertEqual(WorkoutPRDetector.candidates(
            workoutID: second.id, exercises: second.exercises, sets: second.sets,
            existingLifts: [], completedWorkouts: [later, first, second],
            excludingCompletedWorkoutID: second.id, before: second.completedAt
        ).count, 1)
    }

    @MainActor
    func testBackdatedWorkoutPRPreviewUsesTheSavedDateAndRefreshesAtBenchmark() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        var clock = referenceDate.addingTimeInterval(-60)
        let store = ActiveWorkoutStore(repository: repository, now: { clock })
        let workout = try XCTUnwrap(store.startFreestyle(
            gymID: nil, bodyweight: nil, unit: .pounds, historyDate: referenceDate.addingTimeInterval(-172_800)
        ))
        clock = referenceDate
        let completionDate = try XCTUnwrap(workout.historyCompletionDate(at: clock))
        let historical = makeExerciseHistoryWorkout(
            completedAt: completionDate.addingTimeInterval(-60), unit: .pounds, sets: [(200, 5, false, true)]
        )
        let later = makeExerciseHistoryWorkout(
            completedAt: completionDate.addingTimeInterval(1), unit: .pounds, sets: [(250, 5, false, true)]
        )
        repository.completedWorkouts = [later, historical]
        var lift = makeLift(userID: repository.currentProfile.id, weight: 300, exerciseID: "bench", repetitions: 5)
        lift.performedAt = completionDate.addingTimeInterval(-60)
        lift.createdAt = referenceDate.addingTimeInterval(-3600)
        repository.lifts = [lift]
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        store.addExercises([bench])
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        var log = try XCTUnwrap(store.setLogs(for: exercise).first)
        log.weight = 225
        log.reps = 5
        store.updateSet(log)
        XCTAssertTrue(store.applySetCompletion(log, isComplete: true, source: .manual))

        func preview() -> [WorkoutPRCandidate] {
            store.prCandidates(existingLifts: [lift], liftsRevision: repository.liftsRevision)
        }
        XCTAssertEqual(preview().count, 1)
        clock = referenceDate.addingTimeInterval(1)
        XCTAssertEqual(preview().count, 1, "A same-time workout is not a prior benchmark")
        clock = referenceDate.addingTimeInterval(2)
        XCTAssertTrue(preview().isEmpty)
        let reviewedRecords = store.prCandidates(
            existingLifts: [lift], liftsRevision: repository.liftsRevision, at: referenceDate
        )
        let before = repository.computedStatistics().prCount
        let saved = try XCTUnwrap(store.finish(effort: 0, notes: "", at: referenceDate))
        XCTAssertEqual(saved.completedAt, completionDate)
        XCTAssertEqual(saved.duration, 60, accuracy: 0.001)
        XCTAssertEqual(reviewedRecords.map(\.setID), [log.id])
        let savedRecords = WorkoutPRDetector.candidates(
            workoutID: saved.id, exercises: saved.exercises, sets: saved.sets,
            existingLifts: [lift], completedWorkouts: repository.completedWorkouts,
            excludingCompletedWorkoutID: saved.id, before: saved.completedAt
        )
        XCTAssertEqual(savedRecords, reviewedRecords)
        XCTAssertEqual(repository.computedStatistics().prCount - before, reviewedRecords.count)
    }

    private func makeLift(
        userID: UUID,
        weight: Double,
        exerciseID: String = "deadlift",
        repetitions: Int = 1,
        hasVideo: Bool = false,
        visibility: LiftVisibility = .publicLift
    ) -> LiftSubmission {
        LiftSubmission(
            id: UUID(),
            userID: userID,
            exerciseID: exerciseID,
            exerciseName: exerciseID.capitalized,
            weight: weight,
            unit: .pounds,
            normalizedWeightKilograms: RankingCalculator.poundsToKilograms(weight),
            repetitions: repetitions,
            isActualOneRepMax: repetitions == 1,
            estimatedOneRepMax: RankingCalculator.epleyOneRepMax(weight: weight, repetitions: repetitions),
            bodyweightAtLift: 200,
            bodyweightMultiple: RankingCalculator.bodyweightMultiple(oneRepMax: weight, bodyweight: 200),
            equipmentType: .raw,
            variation: "Conventional deadlift",
            gymID: MockData.demoGymID,
            performedAt: .now,
            localVideoURL: nil,
            remoteVideoURL: hasVideo ? URL(string: "https://example.com/lift.mov") : nil,
            demoMediaID: nil,
            caption: "",
            verificationStatus: .videoVerified,
            visibility: visibility,
            createdAt: .now,
            updatedAt: .now
        )
    }

    private func makeProfile(id: UUID = UUID(), username: String = "focused_lifter") -> UserProfile {
        var profile = MockData.emptyProfile
        profile.id = id
        profile.username = username
        profile.displayName = username.replacingOccurrences(of: "_", with: " ").capitalized
        profile.bodyweightPounds = 200
        return profile
    }

    private func makeSetLog(setNumber: Int) -> WorkoutSetLog {
        WorkoutSetLog(
            id: UUID(),
            prescriptionID: UUID(),
            performedAt: .now,
            setNumber: setNumber,
            weight: nil,
            reps: nil,
            rpe: nil,
            isWarmup: false,
            isComplete: false
        )
    }

    private func makeCompletedWorkout(completedAt: Date) -> CompletedWorkout {
        let workoutID = UUID()
        let exerciseID = UUID()
        let exercise = WorkoutExerciseSnapshot(
            id: exerciseID,
            sourcePrescriptionID: nil,
            exerciseID: "barbell_bench_press",
            exerciseName: "Barbell Bench Press",
            bodyPart: "Chest",
            equipment: "Barbell",
            targetSets: 1,
            targetReps: "5",
            restSeconds: 120,
            order: 0,
            notes: "",
            rankingExerciseID: "bench"
        )
        let set = WorkoutSetLog(
            id: UUID(),
            prescriptionID: exerciseID,
            performedAt: completedAt,
            setNumber: 1,
            weight: 225,
            reps: 5,
            rpe: 8,
            isWarmup: false,
            isComplete: true,
            workoutID: workoutID,
            recordedUnit: .pounds
        )
        return CompletedWorkout(
            id: workoutID,
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "Strength Workout",
            dayLabel: completedAt.formatted(.dateTime.weekday(.wide)),
            startedAt: completedAt.addingTimeInterval(-3_600),
            completedAt: completedAt,
            duration: 3_600,
            effort: 3,
            notes: "",
            gymID: nil,
            bodyweight: 210,
            unit: .pounds,
            exercises: [exercise],
            sets: [set],
            linkedSubmissionIDs: []
        )
    }

    func testRecentPRContextResolverPrefersLinkedWorkoutSet() throws {
        let lift = makeLift(userID: UUID(), weight: 225, exerciseID: "bench", repetitions: 5)
        var linkedWorkout = makeCompletedWorkout(completedAt: lift.performedAt)
        linkedWorkout.linkedSubmissionIDs = [lift.id]

        let context = try XCTUnwrap(
            RecentPRDetailView.resolveSetContext(for: lift, in: [linkedWorkout])
        )

        XCTAssertEqual(context.workout.id, linkedWorkout.id)
        XCTAssertEqual(context.exercise.rankingExerciseID, "bench")
        XCTAssertEqual(context.set.weight, 225)
        XCTAssertEqual(context.set.reps, 5)
    }

    func testRepeatedRecentPRContextResolutionPerformance() throws {
        let referenceDate = Date(timeIntervalSince1970: 1_900_000_000)
        var lift = makeLift(userID: UUID(), weight: 225, exerciseID: "bench", repetitions: 5)
        lift.performedAt = referenceDate
        let workouts = (0..<5_000).map { index in
            var workout = makeCompletedWorkout(
                completedAt: referenceDate.addingTimeInterval(-86_400 + Double(index) * 0.2)
            )
            workout.sets[0].weight = Double(index)
            workout.sets[0].reps = 1
            return workout
        }
        var matchingWorkout = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-3_600))
        matchingWorkout.sets[0].weight = 225
        matchingWorkout.sets[0].reps = 5
        let allWorkouts = workouts + [matchingWorkout]
        XCTAssertEqual(
            try XCTUnwrap(RecentPRDetailView.resolveSetContext(for: lift, in: allWorkouts)).workout.id,
            matchingWorkout.id
        )

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<10 {
                _ = RecentPRDetailView.resolveSetContext(for: lift, in: allWorkouts)
            }
        }
    }

    func testLeaderboardTotalUsesOneRepPRsAndAllowsPartialTotals() {
        let profile = makeProfile()
        let userID = profile.id
        var lifts = [
            makeLift(userID: userID, weight: 300, exerciseID: "squat", repetitions: 1),
            makeLift(userID: userID, weight: 225, exerciseID: "bench", repetitions: 1),
            makeLift(userID: userID, weight: 500, exerciseID: "deadlift", repetitions: 1),
            makeLift(userID: userID, weight: 600, exerciseID: "deadlift", repetitions: 5)
        ]
        lifts[0].bodyweightAtLift = 210
        lifts[1].bodyweightAtLift = 230
        lifts[2].bodyweightAtLift = 200
        let entries = RankingCalculator.leaderboardEntries(
            profiles: [profile],
            lifts: lifts,
            rankingType: .total,
            verifiedOnly: false,
            currentUserID: nil
        )

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].score, RankingCalculator.poundsToKilograms(1_025), accuracy: 0.001)
        XCTAssertEqual(entries[0].powerliftingBreakdown?.deadliftKilograms ?? 0, RankingCalculator.poundsToKilograms(500), accuracy: 0.001)

        let relativeEntries = RankingCalculator.leaderboardEntries(
            profiles: [profile],
            lifts: lifts,
            rankingType: .relativeTotal,
            verifiedOnly: false,
            currentUserID: nil
        )
        XCTAssertEqual(relativeEntries.first?.score ?? 0, 1_025 / 230, accuracy: 0.001)

        let partialEntries = RankingCalculator.leaderboardEntries(
            profiles: [profile],
            lifts: [makeLift(userID: userID, weight: 500, exerciseID: "deadlift", repetitions: 1)],
            rankingType: .total,
            verifiedOnly: false,
            currentUserID: nil
        )
        XCTAssertEqual(partialEntries.count, 1)
        XCTAssertNil(partialEntries.first?.powerliftingBreakdown?.benchKilograms)
        XCTAssertEqual(partialEntries.first?.score ?? 0, RankingCalculator.poundsToKilograms(500), accuracy: 0.001)
    }

    func testMostImprovedUsesCurrentAllTimeBestAgainstItsPriorBest() {
        let profile = makeProfile()
        let times = [1_700_000_000.0, 1_710_000_000.0, 1_720_000_000.0]
        let lifts = [100.0, 150.0, 180.0].enumerated().map { index, weight in
            var lift = makeLift(userID: profile.id, weight: weight, exerciseID: "deadlift")
            lift.competitiveMovement = .conventionalDeadlift
            lift.performedAt = Date(timeIntervalSince1970: times[index])
            return lift
        }

        let entries = RankingCalculator.leaderboardEntries(
            profiles: [profile],
            lifts: lifts,
            rankingType: .mostImproved,
            verifiedOnly: false,
            currentUserID: nil
        )

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].lift.id, lifts[2].id)
        XCTAssertEqual(entries[0].score, 20, accuracy: 0.001)

        var noProgress = makeLift(userID: UUID(), weight: 180, exerciseID: "deadlift")
        noProgress.competitiveMovement = .conventionalDeadlift
        let noProgressProfile = makeProfile(id: noProgress.userID)
        XCTAssertTrue(RankingCalculator.leaderboardEntries(
            profiles: [noProgressProfile],
            lifts: [noProgress],
            rankingType: .mostImproved,
            verifiedOnly: false,
            currentUserID: nil
        ).isEmpty)
    }

    @MainActor
    func testDemoLeaderboardSeedsPositiveMostImprovedHistoryIdempotently() {
        let repository = DemoRepository()
        repository.seedDemoLeaderboardDataIfNeeded()
        let firstSeedIDs = Set(repository.lifts.map(\.id))
        repository.seedDemoLeaderboardDataIfNeeded()

        XCTAssertEqual(Set(repository.lifts.map(\.id)), firstSeedIDs)
        let demoProfiles = repository.profiles.filter { $0.id.uuidString.hasPrefix("D0000000-0000-0000-0000-") }
        XCTAssertEqual(demoProfiles.count, 25)
        let demoProfileIDs = Set(demoProfiles.map(\.id))
        let demoLifts = repository.lifts.filter { demoProfileIDs.contains($0.userID) }
        let entries = RankingCalculator.leaderboardEntries(
            profiles: demoProfiles,
            lifts: demoLifts,
            rankingType: .mostImproved,
            verifiedOnly: false,
            currentUserID: nil
        )

        XCTAssertEqual(entries.count, demoProfiles.count)
        XCTAssertTrue(entries.allSatisfy { $0.score > 0 })
        XCTAssertGreaterThan(Set(entries.map(\.score)).count, 1)
    }

    func testPersonalHomeTotalIncludesLiftsExcludedFromCompetitionTotal() {
        let profile = makeProfile()
        let userID = profile.id
        let eligibleLifts = [
            makeLift(userID: userID, weight: 300, exerciseID: "squat"),
            makeLift(userID: userID, weight: 225, exerciseID: "bench"),
            makeLift(userID: userID, weight: 500, exerciseID: "deadlift")
        ]
        let privateSquat = makeLift(userID: userID, weight: 400, exerciseID: "squat", visibility: .privateLift)
        var estimatedBench = makeLift(userID: userID, weight: 260, exerciseID: "bench")
        estimatedBench.isActualOneRepMax = false
        var rejectedDeadlift = makeLift(userID: userID, weight: 600, exerciseID: "deadlift")
        rejectedDeadlift.moderationStatus = .rejected
        let lifts = eligibleLifts + [privateSquat, estimatedBench, rejectedDeadlift]

        let personalTotal = RankingCalculator.totalForUser(userID, lifts: lifts)
        let competition = RankingCalculator.leaderboardEntries(
            profiles: [profile],
            lifts: lifts,
            rankingType: .total,
            verifiedOnly: false,
            currentUserID: userID
        )

        XCTAssertEqual(personalTotal, 1_260, accuracy: 0.001)
        XCTAssertEqual(competition.first?.score ?? 0, RankingCalculator.poundsToKilograms(1_025), accuracy: 0.001)
    }

    @MainActor
    func testLeaderboardRecalculatesAfterLiftEditAndDeletion() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let profile = makeProfile()
        repository.profiles = [profile]
        repository.currentProfile = profile
        var lifts = [
            makeLift(userID: profile.id, weight: 300, exerciseID: "squat"),
            makeLift(userID: profile.id, weight: 225, exerciseID: "bench"),
            makeLift(userID: profile.id, weight: 500, exerciseID: "deadlift")
        ]
        repository.lifts = lifts
        let store = CompetitionStore(repository: repository)
        store.verifiedOnly = false
        let referenceDate = Date.now

        XCTAssertEqual(
            store.leaderboardEntries(referenceDate: referenceDate).first?.score ?? 0,
            RankingCalculator.poundsToKilograms(1_025),
            accuracy: 0.001
        )

        lifts[2].weight = 550
        lifts[2].normalizedWeightKilograms = RankingCalculator.poundsToKilograms(550)
        repository.lifts = lifts
        XCTAssertEqual(
            store.leaderboardEntries(referenceDate: referenceDate).first?.score ?? 0,
            RankingCalculator.poundsToKilograms(1_075),
            accuracy: 0.001
        )

        repository.lifts = Array(lifts.dropLast())
        let afterDeletion = store.leaderboardEntries(referenceDate: referenceDate)
        XCTAssertEqual(afterDeletion.first?.score ?? 0, RankingCalculator.poundsToKilograms(525), accuracy: 0.001)
        XCTAssertNil(afterDeletion.first?.powerliftingBreakdown?.deadliftKilograms)
    }

    func testExerciseLeaderboardUsesSubmittedWeightRatherThanEstimatedMax() {
        let profiles = [makeProfile(username: "first_lifter"), makeProfile(username: "second_lifter")]
        let firstUser = profiles[0].id
        let secondUser = profiles[1].id
        var lighter = makeLift(userID: firstUser, weight: 300, exerciseID: "bench", repetitions: 10)
        lighter.estimatedOneRepMax = 400
        let heavier = makeLift(userID: secondUser, weight: 315, exerciseID: "bench", repetitions: 1)

        let entries = RankingCalculator.leaderboardEntries(
            profiles: profiles,
            lifts: [lighter, heavier],
            rankingType: .absolute,
            verifiedOnly: false,
            currentUserID: nil,
            exerciseID: "bench"
        )

        XCTAssertEqual(entries.first?.profile.id, secondUser)
        XCTAssertEqual(entries.first?.score, heavier.normalizedWeightKilograms)
    }

    @MainActor
    func testExerciseRepFilterAndModeNormalization() {
        let appState = AppState()
        appState.verifiedOnly = false
        appState.selectLeaderboardExercise("deadlift")
        appState.leaderboardFilters.repetitionCount = 1
        XCTAssertEqual(appState.leaderboardFilters.rankingType, .absolute)
        XCTAssertTrue(appState.leaderboardEntries().allSatisfy { $0.lift.repetitions == 1 })

        appState.selectLeaderboardExercise(nil)
        XCTAssertEqual(appState.leaderboardFilters.rankingType, .total)
        XCTAssertNil(appState.leaderboardFilters.repetitionCount)
    }

    func testExactRepetitionLeaderboardIncludesMatchingNonOneRepLifts() {
        let profile = makeProfile()
        let fiveRepLift = makeLift(userID: profile.id, weight: 225, exerciseID: "bench", repetitions: 5)
        let unrelatedLift = makeLift(userID: profile.id, weight: 315, exerciseID: "deadlift", repetitions: 5)
        let privateLift = makeLift(userID: profile.id, weight: 250, exerciseID: "bench", repetitions: 5, visibility: .privateLift)
        let lifts = [fiveRepLift, unrelatedLift, privateLift]

        let defaultEntries = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: lifts, rankingType: .absolute,
            verifiedOnly: false, currentUserID: nil, exerciseID: "bench"
        )
        let exactRepEntries = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: lifts, rankingType: .absolute,
            verifiedOnly: false, currentUserID: nil, exerciseID: "bench", repetitionCount: 5
        )

        XCTAssertTrue(defaultEntries.isEmpty)
        XCTAssertEqual(exactRepEntries.map(\.lift.repetitions), [5])
        XCTAssertEqual(exactRepEntries.map(\.lift.id), [fiveRepLift.id])
        XCTAssertEqual(exactRepEntries.first?.score, fiveRepLift.normalizedWeightKilograms)
    }

    @MainActor
    func testFocusedLeaderboardStartsWithoutSeededOpponents() {
        let appState = AppState()
        XCTAssertTrue(appState.leaderboardEntries().isEmpty)
    }


    func testLegacyModeratorVerifiedStatusMigratesToVideoVerified() throws {
        let data = try XCTUnwrap("\"Moderator Verified\"".data(using: .utf8))

        let status = try JSONDecoder().decode(VerificationStatus.self, from: data)

        XCTAssertEqual(status, .videoVerified)
        XCTAssertEqual(status.rawValue, "Video Verified")
        XCTAssertFalse(VerificationStatus.allCases.map(\.rawValue).contains("Moderator Verified"))
    }

    func testCommunityVerifiedStatusMatchesCanonicalServerLabel() throws {
        let data = try JSONEncoder().encode("Community Verified")
        let status = try JSONDecoder().decode(VerificationStatus.self, from: data)

        XCTAssertEqual(status, .communityVerified)
        XCTAssertTrue(status.isDefaultLeaderboardEligible)
    }

    func testFriendsOnlyLiftVisibilityMatchesServerAndStaysOffPublicRankings() {
        var lift = makeLift(userID: UUID(), weight: 405)
        lift.visibility = .friendsLift

        XCTAssertEqual(LiftVisibility(rawValue: "Friends"), .friendsLift)
        XCTAssertFalse(lift.isLaunchLeaderboardEligible)
    }

    @MainActor
    func testEvidenceFreeOwnerSubmissionCanBePermanentlyDeleted() async throws {
        let repository = DemoRepository()
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.visibility = .privateLift
        lift.verificationStatus = .selfReported
        lift.evidenceStatus = .selfReported
        lift.videoAssetID = nil
        lift.hasProtectedEvidence = false
        repository.lifts = [lift]
        let store = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository)
        )

        try await store.removeSubmission(lift)

        XCTAssertFalse(repository.lifts.contains(where: { $0.id == lift.id }))
    }

    @MainActor
    func testVideoBackedSubmissionUsesCoordinatedRemoval() async throws {
        let repository = DemoRepository()
        var lift = makeLift(userID: repository.currentProfile.id, weight: 405)
        lift.evidenceStatus = .videoBacked
        lift.videoAssetID = UUID()
        repository.lifts = [lift]
        let store = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository)
        )

        try await store.removeSubmission(lift)

        XCTAssertFalse(repository.lifts.contains(where: { $0.id == lift.id }))
    }

    func testAllSubmissionsIncludesSelfReportedTotal() {
        let profile = makeProfile()
        var lifts = [
            makeLift(userID: profile.id, weight: 300, exerciseID: "squat"),
            makeLift(userID: profile.id, weight: 200, exerciseID: "bench"),
            makeLift(userID: profile.id, weight: 400, exerciseID: "deadlift")
        ]
        for index in lifts.indices { lifts[index].verificationStatus = .selfReported }

        let verified = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: lifts, rankingType: .total,
            verifiedOnly: true, currentUserID: nil
        )
        let all = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: lifts, rankingType: .total,
            verifiedOnly: false, currentUserID: nil
        )

        XCTAssertTrue(verified.isEmpty)
        XCTAssertEqual(all.count, 1)
    }

    func testVideoBackedLiftRanksImmediatelyButReportedLiftIsRemovedWhileUnderReview() {
        let profile = makeProfile()
        var lift = makeLift(userID: profile.id, weight: 315, hasVideo: true)
        lift.evidenceStatus = .videoBacked
        lift.videoAssetID = UUID()
        lift.moderationStatus = .clear

        let ranked = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: [lift], rankingType: .absolute,
            verifiedOnly: true, currentUserID: nil
        )
        XCTAssertEqual(ranked.count, 1)

        lift.moderationStatus = .underReview
        let removedFromRanking = RankingCalculator.leaderboardEntries(
            profiles: [profile], lifts: [lift], rankingType: .absolute,
            verifiedOnly: true, currentUserID: nil
        )
        XCTAssertTrue(removedFromRanking.isEmpty)
    }

    @MainActor
    func testActiveWorkoutPersistsAcrossRepositoryRelaunch() {
        let store = InMemoryWorkoutPersistenceStore()
        let firstRepository = DemoRepository(workoutPersistenceStore: store)
        let firstState = AppState(repository: firstRepository)

        XCTAssertTrue(firstState.startFreestyleWorkoutInstance())
        guard let bench = firstState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }) else {
            return XCTFail("Expected canonical bench exercise")
        }
        firstState.addExercisesToActiveWorkout([bench])
        var log = try! XCTUnwrap(firstRepository.workoutSetLogs.first(where: { $0.workoutID == firstState.activeWorkout?.id }))
        log.weight = 275
        log.reps = 5
        log.isComplete = true
        firstState.updateSetLog(log)
        firstRepository.persistWorkoutSnapshot()

        let restoredRepository = DemoRepository(workoutPersistenceStore: store)
        let restoredStore = ActiveWorkoutStore(repository: restoredRepository)
        XCTAssertEqual(restoredRepository.activeWorkout?.id, firstState.activeWorkout?.id)
        XCTAssertEqual(restoredRepository.activeWorkout?.exercises.first?.exerciseID, "barbell_bench_press")
        XCTAssertEqual(restoredRepository.workoutSetLogs.first(where: { $0.id == log.id })?.weight, 275)
        XCTAssertTrue(restoredRepository.workoutSetLogs.first(where: { $0.id == log.id })?.isComplete == true)
        XCTAssertEqual(restoredStore.workout?.id, firstState.activeWorkout?.id)
        let restoredExercise = try! XCTUnwrap(restoredStore.workout?.exercises.first)
        XCTAssertEqual(restoredStore.setLogs(for: restoredExercise).first(where: { $0.id == log.id })?.weight, 275)
        XCTAssertTrue(restoredStore.setLogs(for: restoredExercise).first(where: { $0.id == log.id })?.isComplete == true)
    }

    @MainActor
    func testActiveWorkoutStoreStartsAndMutatesPlannedWorkout() throws {
        let repository = makePlannedRepository()
        let startedAt = Date(timeIntervalSince1970: 1_900_100_000)
        let store = ActiveWorkoutStore(repository: repository, now: { startedAt })
        let session = try XCTUnwrap(repository.workoutSessions.first(where: { session in
            repository.workoutPrescriptions.contains { $0.sessionID == session.id }
        }))
        let planID = repository.workoutWeeks.first(where: { $0.id == session.weekID })?.planID

        let started = try XCTUnwrap(store.startPlanned(
            session: session,
            planID: planID,
            gymID: nil,
            bodyweight: 95,
            unit: .kilograms
        ))

        XCTAssertEqual(started.startedAt, startedAt)
        XCTAssertEqual(started.source, .planned)
        XCTAssertEqual(started.sourceSessionID, session.id)
        XCTAssertEqual(started.sourcePlanID, planID)
        XCTAssertEqual(store.workout?.id, started.id)
        XCTAssertFalse(started.exercises.isEmpty)
        XCTAssertEqual(
            repository.workoutSetLogs.filter { $0.workoutID == started.id }.count,
            started.exercises.reduce(0) { $0 + max(1, $1.targetSets) }
        )
        XCTAssertNil(store.startPlanned(
            session: session,
            planID: planID,
            gymID: nil,
            bodyweight: 95,
            unit: .kilograms
        ))

        let original = try XCTUnwrap(store.workout?.exercises.first)
        let substitute = try XCTUnwrap(MockData.trainingExerciseLibrary.first { item in
            item.id != original.exerciseID &&
                !started.exercises.contains(where: { $0.exerciseID == item.id })
        })
        let replacement = try XCTUnwrap(store.substituteExercise(original, with: substitute))
        XCTAssertEqual(replacement.id, original.id)
        XCTAssertEqual(replacement.exerciseID, substitute.id)
        XCTAssertEqual(replacement.substitutedFromExerciseID, original.exerciseID)
        XCTAssertEqual(store.setLogs(for: replacement).count, max(1, replacement.targetSets))

        let exerciseCountBeforeAdd = try XCTUnwrap(store.workout?.exercises.count)
        let additional = try XCTUnwrap(MockData.trainingExerciseLibrary.first { item in
            !store.workout!.exercises.contains(where: { $0.exerciseID == item.id })
        })
        store.addExercises([additional, additional])
        XCTAssertEqual(store.workout?.exercises.count, exerciseCountBeforeAdd + 1)

        XCTAssertTrue(store.updateSourcePlan())
        let updatedPrescriptions = repository.workoutPrescriptions
            .filter { $0.sessionID == session.id }
            .sorted { $0.order < $1.order }
        let originalPrescriptionIDs = Dictionary(uniqueKeysWithValues: repository.workoutPrescriptions
            .filter { $0.sessionID == session.id }
            .map { ($0.exerciseID, $0.id) })
        XCTAssertEqual(updatedPrescriptions.map(\.exerciseID), store.workout?.exercises.map(\.exerciseID))
        XCTAssertEqual(updatedPrescriptions.map(\.sets), store.workout?.exercises.map(\.targetSets))
        XCTAssertEqual(
            updatedPrescriptions.filter { originalPrescriptionIDs[$0.exerciseID] != nil }.map(\.id),
            updatedPrescriptions.compactMap { originalPrescriptionIDs[$0.exerciseID] }
        )

        store.discard()
        XCTAssertNil(repository.activeWorkout)
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertTrue(repository.workoutSetLogs.isEmpty)
        let freestyle = try XCTUnwrap(store.startFreestyle(
            name: "Evening Training",
            gymID: nil,
            bodyweight: 95,
            unit: .kilograms
        ))
        XCTAssertEqual(freestyle.startedAt, startedAt)
        XCTAssertEqual(freestyle.source, .freestyle)
        XCTAssertEqual(freestyle.name, "Evening Training")
        XCTAssertNil(freestyle.sourceSessionID)
    }

    @MainActor
    func testSubstitutingPlannedExerciseKeepsOnlyRemainingPrescribedSets() throws {
        let repository = makePlannedRepository()
        let store = ActiveWorkoutStore(repository: repository)
        let session = try XCTUnwrap(repository.workoutSessions.first { session in
            repository.workoutPrescriptions.contains { $0.sessionID == session.id && $0.sets > 1 }
        })
        let started = try XCTUnwrap(store.startPlanned(
            session: session,
            planID: repository.workoutWeeks.first(where: { $0.id == session.weekID })?.planID,
            gymID: nil,
            bodyweight: nil,
            unit: .kilograms
        ))
        let original = try XCTUnwrap(started.exercises.first { $0.targetSets > 1 })
        var completedSet = try XCTUnwrap(store.setLogs(for: original).first)
        completedSet.weight = 50
        completedSet.reps = 8
        completedSet.isComplete = true
        store.updateSet(completedSet)
        let substitute = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id != original.exerciseID })

        let replacement = try XCTUnwrap(store.substituteExercise(original, with: substitute))

        XCTAssertEqual(replacement.sourcePrescriptionID, original.sourcePrescriptionID)
        XCTAssertEqual(replacement.targetSets, original.targetSets - 1)
        XCTAssertEqual(store.workout?.exercises.first(where: { $0.id == original.id })?.targetSets, 1)
        XCTAssertEqual(store.setLogs(for: original).filter(\.isComplete).count, 1)
        XCTAssertEqual(store.setLogs(for: replacement).count, original.targetSets - 1)
        XCTAssertEqual(
            repository.workoutSetLogs.filter { $0.workoutID == started.id && !$0.isWarmup }.count,
            started.exercises.reduce(0) { $0 + $1.targetSets }
        )

        var draft = completedSet
        draft.id = UUID()
        draft.setNumber = 2
        draft.isComplete = false
        repository.workoutSetLogs.append(draft)
        XCTAssertNil(repository.substituteActiveWorkoutExercise(currentExerciseID: original.id, substitute: substitute))
        XCTAssertEqual(repository.workoutSetLogs.first { $0.id == draft.id }, draft)
    }

    @MainActor
    func testActiveWorkoutStoreRepeatsCompletedWorkoutWithFreshIdentityAndPrefilledValues() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let sourceDate = Date(timeIntervalSince1970: 1_900_100_000)
        let sourceExercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        let sourceSnapshot = WorkoutExerciseSnapshot(
            id: UUID(),
            sourcePrescriptionID: nil,
            exerciseID: sourceExercise.id,
            exerciseName: sourceExercise.name,
            bodyPart: sourceExercise.bodyPart,
            equipment: sourceExercise.equipment,
            targetSets: 2,
            targetReps: "5",
            restSeconds: 180,
            order: 0,
            notes: "",
            rankingExerciseID: sourceExercise.rankingExerciseID,
            muscleProfile: sourceExercise.resolvedMuscleProfile,
            trackingType: sourceExercise.trackingType
        )
        let sourceWorkoutID = UUID()
        let sourceSet = WorkoutSetLog(
            id: UUID(),
            prescriptionID: sourceSnapshot.id,
            performedAt: sourceDate,
            setNumber: 1,
            weight: 225,
            reps: 5,
            rpe: 8,
            isWarmup: false,
            isComplete: true,
            workoutID: sourceWorkoutID,
            recordedUnit: .pounds
        )
        let completed = CompletedWorkout(
            id: sourceWorkoutID,
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "Evening Training",
            dayLabel: "Monday",
            startedAt: sourceDate,
            completedAt: sourceDate.addingTimeInterval(3600),
            duration: 3600,
            effort: 4,
            notes: "",
            gymID: nil,
            bodyweight: 200,
            unit: .pounds,
            exercises: [sourceSnapshot],
            sets: [sourceSet],
            linkedSubmissionIDs: []
        )
        let store = ActiveWorkoutStore(repository: repository, now: { sourceDate.addingTimeInterval(86400) })

        let repeated = try XCTUnwrap(store.repeatWorkout(completed, gymID: nil, bodyweight: 200, unit: .pounds))
        let repeatedExercise = try XCTUnwrap(repeated.exercises.first)
        let repeatedSet = try XCTUnwrap(store.setLogs(for: repeatedExercise).first)

        XCTAssertNotEqual(repeated.id, completed.id)
        XCTAssertNotEqual(repeatedExercise.id, sourceSnapshot.id)
        XCTAssertEqual(repeatedExercise.exerciseID, sourceSnapshot.exerciseID)
        XCTAssertEqual(repeatedSet.weight, 225)
        XCTAssertEqual(repeatedSet.reps, 5)
        XCTAssertEqual(repeatedSet.rpe, nil)
        XCTAssertFalse(repeatedSet.isComplete)
        XCTAssertEqual(repeatedSet.workoutID, repeated.id)
    }

    @MainActor
    func testWorkoutSetEditsCoalesceSnapshotPersistence() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let store = ActiveWorkoutStore(repository: repository)
        let workout = try XCTUnwrap(store.startFreestyle(
            name: "Coalesced Logging",
            gymID: nil,
            bodyweight: 200,
            unit: .pounds
        ))
        let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        store.addExercises([exercise])
        var log = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id })
        repository.persistWorkoutSnapshot()
        let baselineSaveCount = persistence.saveCount

        log.reps = 5
        store.updateSet(log)
        log.weight = 185
        store.updateSet(log)
        log.rpe = 8
        store.updateSet(log)

        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(persistence.saveCount, baselineSaveCount + 1)

        log.weight = 190
        store.updateSet(log)
        repository.persistWorkoutSnapshot()
        XCTAssertEqual(persistence.saveCount, baselineSaveCount + 2)
    }

    @MainActor
    func testProgramMutationsCoalesceSnapshotPersistence() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let store = ProgramStore(repository: repository)
        repository.persistWorkoutSnapshot()
        let baselineSaveCount = persistence.saveCount

        let plan = try XCTUnwrap(store.createPlan(name: "Coalesced Plan"))
        let week = try XCTUnwrap(store.weeks(planID: plan.id).first)
        let session = try XCTUnwrap(store.sessions(week: week).first)
        store.addExercises(Array(MockData.trainingExerciseLibrary.prefix(3)), to: session)

        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(persistence.saveCount, baselineSaveCount + 1)
    }

    @MainActor
    func testActiveWorkoutDisplayStateTracksSetProgress() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ActiveWorkoutStore(repository: repository)
        let workout = try XCTUnwrap(store.startFreestyle(
            name: "Display State",
            gymID: nil,
            bodyweight: 200,
            unit: .pounds
        ))
        let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "back_squat" })
        store.addExercises([exercise])
        let activeExercise = try XCTUnwrap(store.workout?.exercises.first)
        let log = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id })

        XCTAssertEqual(store.displayState.exercises.map(\.id), [activeExercise.id])
        XCTAssertEqual(store.displayState.completedWorkingSets, 0)
        XCTAssertEqual(store.displayState.plannedWorkingSets, activeExercise.targetSets)
        XCTAssertEqual(store.displayState.progressByExerciseID[activeExercise.id]?.completedWorkingSets, 0)

        var editedLog = log
        editedLog.weight = 225
        editedLog.reps = 5
        store.updateSet(editedLog)

        XCTAssertEqual(store.displayState.completedWorkingSets, 0)
        XCTAssertEqual(store.displayState.totalVolume, 0)

        _ = store.applySetCompletion(editedLog, isComplete: true, source: .manual)

        XCTAssertEqual(store.displayState.completedWorkingSets, 1)
        XCTAssertEqual(store.displayState.progressByExerciseID[activeExercise.id]?.completedWorkingSets, 1)
        XCTAssertEqual(store.displayState.totalVolume, 1_125)

        store.deleteSet(log)

        XCTAssertEqual(store.displayState.completedWorkingSets, 0)
        XCTAssertEqual(store.displayState.progressByExerciseID[activeExercise.id]?.completedWorkingSets, 0)
    }

    @MainActor
    func testRepeatedActiveWorkoutSetLookupPerformance() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ActiveWorkoutStore(repository: repository)
        _ = try XCTUnwrap(store.startFreestyle(
            name: "Large Active Workout",
            gymID: nil,
            bodyweight: 200,
            unit: .pounds
        ))
        store.addExercises(Array(MockData.trainingExerciseLibrary.prefix(40)))
        let activeExercises = try XCTUnwrap(store.workout?.exercises)
        let historicalWorkoutID = UUID()
        let historicalPrescriptionID = UUID()
        repository.workoutSetLogs.append(contentsOf: (0..<25_000).map { index in
            WorkoutSetLog(
                id: UUID(),
                prescriptionID: historicalPrescriptionID,
                performedAt: .now,
                setNumber: index + 1,
                weight: 100,
                reps: 5,
                rpe: nil,
                isWarmup: false,
                isComplete: true,
                workoutID: historicalWorkoutID,
                recordedUnit: .pounds
            )
        })
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                for exercise in activeExercises {
                    _ = store.setLogs(for: exercise)
                }
                _ = store.displayState
            }
        }
    }

    @MainActor
    func testEmptyPlanAndDatedWorkoutSchedulingPreserveHistory() throws {
        let repository = makePlannedRepository()
        let state = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        let start = Calendar.current.startOfDay(for: .now)
        XCTAssertTrue(state.createWorkoutPlan(name: "Date audit", startDate: start))
        let plan = try XCTUnwrap(state.selectedWorkoutPlan)
        let week = try XCTUnwrap(state.selectedPlanWeeks.first)
        XCTAssertTrue(state.sessions(for: week).isEmpty)
        XCTAssertEqual(repository.workoutPlanProgressionSettings.first { $0.planID == plan.id }?.startedAt, start)
        let session = state.programStore.addSession(to: week, day: Calendar.current.weekdayName(for: Calendar.current.component(.weekday, from: start)), name: "Test workout")
        state.programStore.addExercises(Array(MockData.trainingExerciseLibrary.prefix(2)), to: session)
        let originalPrescriptions = state.prescriptions(for: session)
        let history = repository.completedWorkouts
        let target = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 8, to: start))
        XCTAssertTrue(state.scheduleWorkoutSession(session, on: target, duplicate: true))
        let nextWeek = try XCTUnwrap(state.selectedPlanWeeks.first { $0.weekNumber == 2 })
        let copy = try XCTUnwrap(state.sessions(for: nextWeek).first)
        XCTAssertEqual(state.scheduledDate(for: copy), target)
        XCTAssertEqual(state.prescriptions(for: copy).map(\.exerciseID), originalPrescriptions.map(\.exerciseID))
        XCTAssertTrue(Set(state.prescriptions(for: copy).map(\.id)).isDisjoint(with: originalPrescriptions.map(\.id)))
        XCTAssertFalse(state.scheduleWorkoutSession(session, on: target, duplicate: true))
        XCTAssertEqual(state.sessions(for: nextWeek).count, 1)
        let movedDate = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 9, to: start))
        XCTAssertTrue(state.scheduleWorkoutSession(copy, on: movedDate, duplicate: false))
        let moved = try XCTUnwrap(repository.workoutSessions.first { $0.id == copy.id })
        XCTAssertEqual(state.scheduledDate(for: moved), movedDate)
        XCTAssertEqual(state.scheduledDate(for: session), start)
        XCTAssertEqual(repository.completedWorkouts, history)
        XCTAssertFalse(state.scheduleWorkoutSession(session, on: start.addingTimeInterval(-86400), duplicate: true))
        XCTAssertEqual(state.selectedPlanWeeks.count, 2)
        XCTAssertTrue(state.startWorkout(session))
        XCTAssertFalse(state.scheduleWorkoutSession(session, on: movedDate, duplicate: true))
        XCTAssertFalse(state.selectWorkoutPlan(nil))
    }

    @MainActor
    func testDeletingPopulatedPlanRetainsSavedWorkoutSnapshots() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = try XCTUnwrap(repository.seedDemoProgramHistoryIfNeeded())
        let plan = try XCTUnwrap(repository.workoutPlans.first { $0.id == planID })
        let history = repository.completedWorkouts.filter { $0.sourcePlanID == planID }
        XCTAssertFalse(history.isEmpty)
        XCTAssertFalse(history.flatMap(\.completedWorkingSets).isEmpty)
        repository.deleteWorkoutPlan(plan)
        XCTAssertFalse(repository.workoutPlans.contains { $0.id == planID })
        XCTAssertFalse(repository.workoutWeeks.contains { $0.planID == planID })
        XCTAssertEqual(repository.completedWorkouts.filter { $0.sourcePlanID == planID }, history)
    }

    @MainActor
    func testProgramStoreOwnsSelectedPlanProjectionsAndLifecycle() throws {
        let repository = makePlannedRepository()
        let createdAt = Date(timeIntervalSince1970: 1_900_200_000)
        let createdID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let store = ProgramStore(
            repository: repository,
            now: { createdAt },
            makeID: { createdID }
        )
        let existingPlan = try XCTUnwrap(store.plans.first)

        XCTAssertEqual(store.plan(id: existingPlan.id), existingPlan)
        XCTAssertEqual(store.phases(planID: existingPlan.id), store.phases(planID: existingPlan.id).sorted { $0.order < $1.order })
        XCTAssertEqual(store.weeks(planID: existingPlan.id), store.weeks(planID: existingPlan.id).sorted { $0.weekNumber < $1.weekNumber })
        XCTAssertNil(store.createPlan(name: "   "))

        let created = try XCTUnwrap(store.createPlan(name: "  Meet Prep  "))
        XCTAssertEqual(created.id, createdID)
        XCTAssertEqual(created.name, "Meet Prep")
        XCTAssertEqual(created.createdAt, createdAt)
        XCTAssertEqual(store.phases(planID: created.id).first?.name, "Base Phase")
        XCTAssertEqual(store.phases(planID: created.id).first?.durationWeeks, 1)
        XCTAssertEqual(store.weeks(planID: created.id).count, 1)
        XCTAssertTrue(store.renamePlan(id: created.id, to: "  Updated Prep "))
        XCTAssertEqual(store.plan(id: created.id)?.name, "Updated Prep")
        XCTAssertFalse(store.renamePlan(id: created.id, to: "  "))

        let copy = try XCTUnwrap(store.duplicatePlan(id: created.id))
        XCTAssertEqual(copy.name, "Updated Prep Copy")
        let deletion = try XCTUnwrap(store.deletePlan(id: created.id))
        XCTAssertEqual(deletion.deletedPlanID, created.id)
        XCTAssertNil(store.plan(id: created.id))
        XCTAssertNotNil(store.plan(id: copy.id))
    }

    @MainActor
    func testProgramStoreSavesCompletedWorkoutAsRoutine() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ProgramStore(repository: repository)
        let completed = CompletedWorkout(
            id: UUID(),
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "Saturday Strength",
            dayLabel: "Saturday",
            startedAt: .now,
            completedAt: .now,
            duration: 3600,
            effort: 4,
            notes: "",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [],
            sets: [],
            linkedSubmissionIDs: []
        )

        let routine = try XCTUnwrap(store.saveWorkoutAsRoutine(completed))
        let week = try XCTUnwrap(store.weeks(planID: routine.id).first)
        let session = try XCTUnwrap(store.sessions(week: week).first)

        XCTAssertEqual(routine.name, "Saturday Strength Routine")
        XCTAssertEqual(session.name, "Saturday Strength")
        XCTAssertEqual(session.day, "Saturday")
    }

    @MainActor
    func testProgramStoreCreatesPlanFromMultipleCompletedWorkoutsInChronologicalOrder() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ProgramStore(repository: repository)
        let monday = Date(timeIntervalSince1970: 1_704_067_200)
        var firstWorkout = makeCompletedWorkout(completedAt: monday)
        firstWorkout.name = "Push"
        firstWorkout.dayLabel = "Monday"
        firstWorkout.exercises[0].targetSets = 3
        firstWorkout.exercises[0].targetReps = "6–8"
        firstWorkout.exercises[0].restSeconds = 90
        firstWorkout.exercises[0].notes = "Pause each rep"
        var unperformedExercise = firstWorkout.exercises[0]
        unperformedExercise.id = UUID()
        unperformedExercise.exerciseID = "lat_raise"
        unperformedExercise.exerciseName = "Unperformed Exercise"
        firstWorkout.exercises.append(unperformedExercise)

        var secondWorkout = makeCompletedWorkout(completedAt: monday.addingTimeInterval(86_400))
        secondWorkout.name = "Pull"
        secondWorkout.dayLabel = "Tuesday"

        let plan = try XCTUnwrap(store.createPlan(
            fromWorkouts: [secondWorkout, firstWorkout],
            name: "  Freestyle Block  "
        ))
        let week = try XCTUnwrap(store.weeks(planID: plan.id).first)
        let sessions = store.sessions(week: week)

        XCTAssertEqual(plan.name, "Freestyle Block")
        XCTAssertEqual(sessions.map(\.name), ["Push", "Pull"])
        XCTAssertEqual(sessions.map(\.day), ["Monday", "Tuesday"])
        let pushPrescription = try XCTUnwrap(store.prescriptions(session: sessions[0]).first)
        XCTAssertEqual(pushPrescription.exerciseID, "barbell_bench_press")
        XCTAssertEqual(pushPrescription.sets, 3)
        XCTAssertEqual(pushPrescription.reps, "6–8")
        XCTAssertEqual(pushPrescription.restSeconds, 90)
        XCTAssertEqual(pushPrescription.notes, "Pause each rep")
        XCTAssertEqual(store.prescriptions(session: sessions[0]).count, 1)
        XCTAssertEqual(store.prescriptions(session: sessions[1]).count, 1)

        let reorderedPlan = try XCTUnwrap(store.createPlan(
            fromWorkouts: [secondWorkout, firstWorkout],
            name: "Reviewed Order",
            preserveOrder: true
        ))
        let reorderedWeek = try XCTUnwrap(store.weeks(planID: reorderedPlan.id).first)
        let reorderedSessions = store.sessions(week: reorderedWeek)
        XCTAssertEqual(reorderedSessions.map(\.name), ["Pull", "Push"])
        XCTAssertEqual(reorderedSessions.map(\.day), ["Tuesday", "Monday"])
        XCTAssertEqual(store.prescriptions(session: reorderedSessions[1]).first?.restSeconds, 90)
    }

    @MainActor
    func testProgramStoreQueuesSessionsAndAdvancesPastCompletedOrSkippedEntries() throws {
        let repository = makePlannedRepository()
        let store = ProgramStore(repository: repository)
        let plan = try XCTUnwrap(store.plans.first)
        let sessions = Array(store.weeks(planID: plan.id).flatMap { store.sessions(week: $0) }.prefix(3))
        XCTAssertEqual(sessions.count, 3)

        let queuedIDs = Array(sessions.map(\.id).reversed())
        XCTAssertTrue(store.setQueue(planID: plan.id, enabled: true, sessionIDs: queuedIDs))
        XCTAssertTrue(store.queueEnabled(planID: plan.id))
        XCTAssertEqual(store.queuedSessions(planID: plan.id).map(\.id), queuedIDs)
        XCTAssertEqual(store.nextQueuedSession(planID: plan.id, completedWorkouts: [])?.id, sessions[2].id)

        var completed = makeCompletedWorkout(completedAt: .now)
        completed.sourceSessionID = sessions[2].id
        XCTAssertEqual(store.nextQueuedSession(planID: plan.id, completedWorkouts: [completed])?.id, sessions[1].id)

        repository.setWorkoutSessionOutcome(sessions[1], outcome: .skipped)
        XCTAssertEqual(store.nextQueuedSession(planID: plan.id, completedWorkouts: [completed])?.id, sessions[0].id)

        XCTAssertTrue(store.setQueue(planID: plan.id, enabled: false))
        let addedSession = store.addSession(to: try XCTUnwrap(store.weeks(planID: plan.id).first), day: "Sunday", name: "Added day")
        XCTAssertTrue(store.setQueue(planID: plan.id, enabled: true))
        let reenabledQueue = store.queuedSessions(planID: plan.id).map(\.id)
        XCTAssertEqual(Array(reenabledQueue.prefix(3)), queuedIDs)
        XCTAssertEqual(Set(reenabledQueue), Set(store.weeks(planID: plan.id).flatMap { store.sessions(week: $0) }.map(\.id)))
        XCTAssertTrue(reenabledQueue.contains(addedSession.id))
    }

    @MainActor
    func testFlexiblePlanAllowsLaterWorkoutFirstAndPreservesRemainingSessions() throws {
        let state = makePlannedAppState()
        XCTAssertTrue(state.setSelectedPlanScheduleMode(.flexible))
        let available = state.availableFlexibleWorkoutSessions
        XCTAssertGreaterThanOrEqual(available.count, 3)
        let chosen = available[2]
        XCTAssertNil(state.scheduledWorkout())
        XCTAssertNil(state.nextQueuedWorkoutSession)
        XCTAssertNil(state.missedScheduledWorkout())
        XCTAssertNil(state.scheduledDate(for: chosen))
        XCTAssertEqual(state.currentSelectedProgramWeek?.id, available[0].weekID)

        XCTAssertTrue(state.startWorkout(chosen))
        XCTAssertEqual(state.activeWorkout?.sourceSessionID, chosen.id)
        XCTAssertFalse(state.setSelectedPlanScheduleMode(.weekdays))
        let workout = try XCTUnwrap(state.activeWorkout)
        var set = try XCTUnwrap(state.repository.workoutSetLogs.first { $0.workoutID == workout.id })
        set.weight = 80
        set.reps = 5
        set.isWarmup = false
        set.isComplete = true
        state.repository.updateWorkoutSetLog(set)
        let saved = try XCTUnwrap(state.finishActiveWorkout(effort: 3, notes: "Flexible order"))
        XCTAssertEqual(saved.sourceSessionID, chosen.id)
        XCTAssertTrue(Calendar.current.isDateInToday(saved.completedAt))
        let remaining = state.availableFlexibleWorkoutSessions.map(\.id)
        XCTAssertFalse(remaining.contains(chosen.id))
        XCTAssertTrue(remaining.contains(available[0].id))
        XCTAssertTrue(remaining.contains(available[1].id))
        XCTAssertEqual(state.currentSelectedProgramWeek?.id, available[0].weekID)
        XCTAssertTrue(state.setSelectedPlanScheduleMode(.weekdays))
        XCTAssertEqual(state.selectedPlanScheduleMode, .weekdays)
        XCTAssertTrue(state.completedWorkouts.contains { $0.id == saved.id })
        XCTAssertNotNil(state.scheduledDate(for: available[0]))
    }

    @MainActor
    func testFlexibleSchedulePersistsAndOldPlansKeepTheirSchedule() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let store = ProgramStore(repository: repository)
        let plan = try XCTUnwrap(store.plans.first)
        XCTAssertTrue(store.setQueue(planID: plan.id, enabled: true, allowsAnyOrder: true))
        repository.persistWorkoutSnapshot()
        let restored = DemoRepository(workoutPersistenceStore: persistence)
        let restoredPlan = try XCTUnwrap(restored.workoutPlans.first { $0.id == plan.id })
        XCTAssertEqual(restoredPlan.scheduleMode, .flexible)
        let encoded = try JSONEncoder().encode(restoredPlan)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "allowsAnyOrder")
        let oldOrdered = try JSONDecoder().decode(WorkoutPlan.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(oldOrdered.scheduleMode, .inOrder)
        legacy["queueEnabled"] = false
        let oldCalendar = try JSONDecoder().decode(WorkoutPlan.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(oldCalendar.scheduleMode, .weekdays)

        let empty = try XCTUnwrap(store.createPlan(name: "Flexible blank", startDate: .now, schedule: .flexible))
        XCTAssertEqual(empty.scheduleMode, .flexible)
        XCTAssertTrue(store.weeks(planID: empty.id).flatMap { store.sessions(week: $0) }.isEmpty)
        let history = makeCompletedWorkout(completedAt: .now)
        let fromHistory = try XCTUnwrap(store.createPlanFromHistory(
            name: "Flexible history", assignments: [(history, 2), (history, 4)],
            durationWeeks: 2, startDate: .now, preferredUnit: .kilograms, schedule: .flexible
        ))
        XCTAssertEqual(fromHistory.scheduleMode, .flexible)
        XCTAssertEqual(store.availableFlexibleSessions(planID: fromHistory.id, completedWorkouts: []).count, 4)

        let orderedPlan = try XCTUnwrap(store.createPlan(name: "In order blank", startDate: .now, schedule: .inOrder))
        let orderedWeek = try XCTUnwrap(store.weeks(planID: orderedPlan.id).first)
        let addedSession = store.addSession(to: orderedWeek, day: "Monday", name: "Push")
        store.addExercises(Array(MockData.trainingExerciseLibrary.prefix(1)), to: addedSession)
        XCTAssertEqual(store.nextQueuedSession(planID: orderedPlan.id, completedWorkouts: [])?.id, addedSession.id)
    }

    @MainActor
    func testProgramStoreOwnsWeekSessionAndPrescriptionMutations() throws {
        let repository = makePlannedRepository()
        let generatedIDs = [
            UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
            UUID(uuidString: "10000000-0000-0000-0000-000000000003")!
        ]
        var generatedIndex = 0
        let store = ProgramStore(repository: repository, makeID: {
            defer { generatedIndex += 1 }
            return generatedIDs[generatedIndex]
        })
        let plan = try XCTUnwrap(store.plans.first)
        let week = store.addWeek(planID: plan.id)
        let session = store.addSession(to: week, day: "Saturday", name: "   ")
        XCTAssertEqual(session.name, "Workout")

        let exercises = Array(MockData.trainingExerciseLibrary.prefix(2))
        XCTAssertEqual(exercises.count, 2)
        store.addExercises(exercises, to: session)
        var prescriptions = store.prescriptions(session: session)
        XCTAssertEqual(prescriptions.map(\.id), Array(generatedIDs.prefix(2)))
        XCTAssertEqual(prescriptions.map(\.order), [0, 1])
        XCTAssertEqual(prescriptions.map(\.exerciseID), exercises.map(\.id))

        let custom = store.addExercise(
            exercises[0],
            to: session,
            sets: 0,
            reps: "   ",
            restSeconds: 75
        )
        XCTAssertEqual(custom.id, generatedIDs[2])
        XCTAssertEqual(custom.sets, 1)
        XCTAssertEqual(custom.reps, "8-12")
        XCTAssertEqual(custom.order, 2)

        store.deletePrescription(prescriptions.removeFirst())
        XCTAssertEqual(store.prescriptions(session: session).count, 2)
        let clone = store.cloneWeek(week)
        XCTAssertEqual(store.sessions(week: clone).count, 1)
        XCTAssertEqual(store.prescriptions(session: try XCTUnwrap(store.sessions(week: clone).first)).count, 2)

        store.deleteWeek(week)
        XCTAssertFalse(store.weeks(planID: plan.id).contains { $0.id == week.id })
        XCTAssertFalse(repository.workoutSessions.contains { $0.id == session.id })
        XCTAssertFalse(repository.workoutPrescriptions.contains { $0.sessionID == session.id })
    }

    @MainActor
    func testUpdatingPlanLinksAddedExercisesThroughRepeatedSaveAndReload() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let plan = try XCTUnwrap(repository.workoutPlans.first)
        let session = try XCTUnwrap(repository.workoutSessions.first { session in
            repository.workoutPrescriptions.contains { $0.sessionID == session.id }
        })
        let workout = try XCTUnwrap(repository.startWorkout(session: session, planID: plan.id, gymID: nil, bodyweight: nil, unit: .pounds))
        let added = try XCTUnwrap(MockData.trainingExerciseLibrary.first { exercise in
            ExerciseTrackingKind(exercise.trackingType) == .weightReps &&
                !workout.exercises.contains { $0.exerciseID == exercise.id }
        })
        repository.addExercisesToActiveWorkout([added])
        var draft = try XCTUnwrap(repository.activeWorkout)
        let exerciseIndex = try XCTUnwrap(draft.exercises.firstIndex { $0.exerciseID == added.id })
        draft.exercises[exerciseIndex].targetRIR = 2
        repository.activeWorkout = draft
        let exercise = draft.exercises[exerciseIndex]
        let draftSets = repository.workoutSetLogs.filter { $0.workoutID == workout.id && $0.prescriptionID == exercise.id }
        XCTAssertFalse(draftSets.isEmpty)

        XCTAssertTrue(repository.updateSourcePlanFromActiveWorkout())
        let linked = try XCTUnwrap(repository.activeWorkout?.exercises.first { $0.id == exercise.id }?.sourcePrescriptionID)
        XCTAssertEqual(repository.workoutPrescriptions.first { $0.id == linked }?.exerciseID, added.id)
        XCTAssertTrue(repository.updateSourcePlanFromActiveWorkout())
        XCTAssertEqual(repository.activeWorkout?.exercises.first { $0.id == exercise.id }?.sourcePrescriptionID, linked)
        XCTAssertEqual(repository.workoutPrescriptions.filter { $0.sessionID == session.id && $0.exerciseID == added.id }.map(\.id), [linked])
        repository.persistWorkoutSnapshot()

        let resumed = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(resumed.activeWorkout?.exercises.first { $0.id == exercise.id }?.sourcePrescriptionID, linked)
        XCTAssertEqual(resumed.workoutSetLogs.filter { $0.workoutID == workout.id && $0.prescriptionID == exercise.id }.map(\.id), draftSets.map(\.id))
        for var set in draftSets {
            set.weight = 100
            set.reps = 8
            set.rpe = 8
            set.isComplete = true
            resumed.updateWorkoutSetLog(set)
        }
        let completed = try XCTUnwrap(resumed.finishActiveWorkout(effort: 3, notes: ""))
        XCTAssertEqual(completed.exercises.first { $0.id == exercise.id }?.sourcePrescriptionID, linked)
        resumed.persistWorkoutSnapshot()

        let reloaded = DemoRepository(workoutPersistenceStore: persistence)
        let presentation = ProgramWeekPresentation(
            sessions: [session],
            prescriptions: reloaded.workoutPrescriptions.filter { $0.sessionID == session.id },
            workoutSetLogs: reloaded.workoutSetLogs,
            completedWorkouts: reloaded.completedWorkouts.filter { $0.id == completed.id },
            catalog: MockData.trainingExerciseLibrary
        )
        XCTAssertTrue(presentation.completedPrescriptionIDs.contains(linked))
        XCTAssertEqual(presentation.rirSummary?.target, 2)
        XCTAssertEqual(presentation.rirSummary?.estimated, 2)
        XCTAssertEqual(presentation.rirSummary?.setCount, draftSets.count)
    }

    @MainActor
    func testProgramCurrentWeekCacheInvalidatesWithProgramChanges() throws {
        let repository = makePlannedRepository()
        let store = ProgramStore(repository: repository)
        let plan = try XCTUnwrap(repository.workoutPlans.first)
        let previousCurrentWeek = try XCTUnwrap(store.currentWeek(planID: plan.id))
        let earlierWeek = WorkoutWeek(
            id: UUID(),
            planID: plan.id,
            phaseID: previousCurrentWeek.phaseID,
            weekNumber: 0,
            title: "Preparation",
            notes: ""
        )

        repository.workoutWeeks.append(earlierWeek)

        XCTAssertEqual(store.currentWeek(planID: plan.id)?.id, earlierWeek.id)
    }

    @MainActor
    func testDuplicatingFlexiblePlanRemapsQueueAndPreservesSubstitutions() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let store = ProgramStore(repository: repository)
        let source = try XCTUnwrap(store.plans.first)
        let weeks = store.weeks(planID: source.id)
        let sessions = Array(weeks.flatMap { store.sessions(week: $0) }.prefix(3).reversed())
        XCTAssertEqual(sessions.count, 3)
        let selectedSession = try XCTUnwrap(sessions.first)
        var prescription = try XCTUnwrap(store.prescriptions(session: selectedSession).first)
        prescription.substitutionExerciseIDs = ["barbell_bench_press"]
        repository.updateWorkoutPrescription(prescription)
        XCTAssertTrue(store.setQueue(planID: source.id, enabled: true, sessionIDs: sessions.map(\.id), allowsAnyOrder: true))

        let copy = try XCTUnwrap(store.duplicatePlan(id: source.id))
        repository.persistWorkoutSnapshot()
        let restoredStore = ProgramStore(repository: DemoRepository(workoutPersistenceStore: persistence))
        let restoredCopy = try XCTUnwrap(restoredStore.plan(id: copy.id))
        let copiedQueue = restoredStore.queuedSessions(planID: copy.id)
        XCTAssertEqual(restoredCopy.scheduleMode, .flexible)
        XCTAssertFalse(restoredCopy.isActive)
        XCTAssertEqual(restoredStore.queuedSessions(planID: source.id).map(\.id), sessions.map(\.id))
        XCTAssertEqual(copiedQueue.map(\.name), sessions.map(\.name))
        XCTAssertEqual(copiedQueue.map(\.order), sessions.map(\.order))
        XCTAssertTrue(Set(copiedQueue.map(\.id)).isDisjoint(with: sessions.map(\.id)))
        let copiedSlot = try XCTUnwrap(restoredStore.prescriptions(session: XCTUnwrap(copiedQueue.first)).first { $0.order == prescription.order })
        XCTAssertEqual(copiedSlot.substitutionExerciseIDs, prescription.substitutionExerciseIDs)

        let sourceWeek = try XCTUnwrap(weeks.first { $0.id == selectedSession.weekID })
        let clonedWeek = store.cloneWeek(sourceWeek)
        let clonedSession = try XCTUnwrap(store.sessions(week: clonedWeek).first { $0.order == selectedSession.order })
        XCTAssertEqual(store.prescriptions(session: clonedSession).first { $0.order == prescription.order }?.substitutionExerciseIDs,
                       prescription.substitutionExerciseIDs)
    }

    @MainActor
    func testCloningWeekAndDuplicatingWorkoutPreserveFlexibleSchedule() throws {
        let state = makePlannedAppState()
        XCTAssertTrue(state.setSelectedPlanScheduleMode(.flexible))
        let originalQueue = state.selectedPlanQueuedSessions.map(\.id)
        let week = try XCTUnwrap(state.selectedPlanWeeks.first)
        let clonedWeek = state.cloneWeek(week)
        let clonedSessions = state.sessions(for: clonedWeek)
        XCTAssertFalse(clonedSessions.isEmpty)
        XCTAssertEqual(state.selectedPlanScheduleMode, .flexible)
        XCTAssertEqual(state.selectedPlanQueuedSessions.map(\.id), originalQueue + clonedSessions.map(\.id))

        let source = try XCTUnwrap(clonedSessions.first)
        let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        let freeDay = try XCTUnwrap(days.first { day in
            !clonedSessions.contains { $0.day.caseInsensitiveCompare(day) == .orderedSame }
        })
        XCTAssertTrue(state.duplicateWorkoutSession(source, day: freeDay))
        let duplicated = try XCTUnwrap(state.sessions(for: clonedWeek).first { $0.day == freeDay })
        XCTAssertEqual(state.selectedPlanScheduleMode, .flexible)
        XCTAssertEqual(state.selectedPlanQueuedSessions.map(\.id), originalQueue + clonedSessions.map(\.id) + [duplicated.id])
    }

    @MainActor
    func testAppendingPlanExercisesAfterRemovalKeepsDistinctOrderOnReload() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let store = ProgramStore(repository: repository)
        let plan = try XCTUnwrap(store.plans.first)
        let week = store.addWeek(planID: plan.id)
        let session = store.addSession(to: week, day: "Monday", name: "Order")
        let exercises = Array(MockData.trainingExerciseLibrary.prefix(6))
        XCTAssertEqual(exercises.count, 6)
        store.addExercises(Array(exercises.prefix(3)), to: session)
        let middle = try XCTUnwrap(store.prescriptions(session: session).first { $0.order == 1 })
        store.deletePrescription(middle)

        let single = store.addExercise(exercises[3], to: session, sets: 2, reps: "8", restSeconds: 60)
        XCTAssertEqual(single.order, 3)
        store.addExercises(Array(exercises.suffix(2)), to: session)
        repository.persistWorkoutSnapshot()

        let restoredStore = ProgramStore(repository: DemoRepository(workoutPersistenceStore: persistence))
        let ordered = restoredStore.prescriptions(session: session)
        XCTAssertEqual(ordered.map(\.order), [0, 2, 3, 4, 5])
        XCTAssertEqual(ordered.map(\.exerciseID), [0, 2, 3, 4, 5].map { exercises[$0].id })
    }

    @MainActor
    func testProgramStoreValidatesProgramSetupBeforeRepositoryMutation() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ProgramStore(repository: repository)
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first(where: { !$0.requiredTrainingMaxExerciseIDs.isEmpty }))
        let initialPlanCount = store.plans.count

        XCTAssertNil(store.startProgram(
            template: template,
            startDate: .now,
            scheduledWeekdays: [],
            method: .fixed,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        ))
        XCTAssertNil(store.startProgram(
            template: template,
            startDate: .now,
            scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .percentage,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        ))
        XCTAssertEqual(store.plans.count, initialPlanCount)
    }

    @MainActor
    func testRepeatedProgramGraphReadPerformance() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var plans: [WorkoutPlan] = []
        var phases: [WorkoutPhase] = []
        var weeks: [WorkoutWeek] = []
        var sessions: [WorkoutSession] = []
        var prescriptions: [WorkoutExercisePrescription] = []

        for planIndex in 0..<80 {
            let plan = WorkoutPlan(
                id: UUID(),
                name: "Plan \(planIndex)",
                createdAt: .now,
                goal: "Performance",
                notes: "",
                isActive: planIndex == 0
            )
            plans.append(plan)
            let phase = WorkoutPhase(
                id: UUID(),
                planID: plan.id,
                name: "Build",
                order: 0,
                goal: "Performance",
                durationWeeks: 12
            )
            phases.append(phase)
            for weekNumber in 1...12 {
                let week = WorkoutWeek(
                    id: UUID(),
                    planID: plan.id,
                    phaseID: phase.id,
                    weekNumber: weekNumber,
                    title: "Week \(weekNumber)",
                    notes: ""
                )
                weeks.append(week)
                for sessionOrder in 0..<4 {
                    let session = WorkoutSession(
                        id: UUID(),
                        weekID: week.id,
                        day: "Monday",
                        name: "Session \(sessionOrder)",
                        order: sessionOrder,
                        notes: ""
                    )
                    sessions.append(session)
                    for exerciseOrder in 0..<8 {
                        prescriptions.append(WorkoutExercisePrescription(
                            id: UUID(),
                            sessionID: session.id,
                            exerciseID: "exercise_\(exerciseOrder)",
                            exerciseName: "Exercise \(exerciseOrder)",
                            bodyPart: "Full Body",
                            equipment: "Barbell",
                            sets: 3,
                            reps: "5",
                            restSeconds: 120,
                            order: exerciseOrder,
                            notes: ""
                        ))
                    }
                }
            }
        }

        repository.workoutPlans = plans
        repository.workoutPhases = phases
        repository.workoutWeeks = weeks
        repository.workoutSessions = sessions
        repository.workoutPrescriptions = prescriptions
        let store = ProgramStore(repository: repository)
        let targetPlan = try XCTUnwrap(plans.first)
        let targetWeek = try XCTUnwrap(weeks.first)
        let targetSession = try XCTUnwrap(sessions.first)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<50 {
                _ = store.plan(id: targetPlan.id)
                _ = store.phases(planID: targetPlan.id)
                _ = store.weeks(planID: targetPlan.id)
                _ = store.currentWeek(planID: targetPlan.id)
                _ = store.sessions(week: targetWeek)
                _ = store.prescriptions(session: targetSession)
            }
        }
    }

    @MainActor
    func testRepeatedProgramWeekPresentationPreparationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let planID = UUID()
        let weekID = UUID()
        let targetSessionIDs = (0..<8).map { _ in UUID() }
        let targetPrescriptionIDs = targetSessionIDs.flatMap { sessionID in
            (0..<25).map { order in
                WorkoutExercisePrescription(
                    id: UUID(), sessionID: sessionID, exerciseID: "exercise_\(order)",
                    exerciseName: "Exercise \(order)", bodyPart: "Full Body", equipment: "Barbell",
                    sets: 3, reps: "5", restSeconds: 120, order: order, notes: ""
                )
            }
        }
        let unrelatedPrescriptions = (0..<4_000).map { index in
            WorkoutExercisePrescription(
                id: UUID(), sessionID: UUID(), exerciseID: "unrelated_\(index)",
                exerciseName: "Unrelated \(index)", bodyPart: "Full Body", equipment: "Barbell",
                sets: 3, reps: "5", restSeconds: 120, order: index, notes: ""
            )
        }
        let catalog = (0..<5_000).map { index in
            TrainingExerciseCatalogItem(
                id: "exercise_\(index)", name: "Exercise \(index)", bodyPart: "Full Body",
                workoutCategory: "Strength", defaultSets: 3, defaultReps: "5", symbolName: "dumbbell.fill"
            )
        }
        repository.workoutWeeks = [WorkoutWeek(
            id: weekID, planID: planID, phaseID: UUID(), weekNumber: 1, title: "Week 1", notes: ""
        )]
        repository.workoutSessions = targetSessionIDs.map {
            WorkoutSession(id: $0, weekID: weekID, day: "Monday", name: "Session", order: 0, notes: "")
        }
        repository.workoutPrescriptions = targetPrescriptionIDs + unrelatedPrescriptions
        repository.workoutSetLogs = (0..<8_000).map { index in
            WorkoutSetLog(
                id: UUID(), prescriptionID: targetPrescriptionIDs[index % targetPrescriptionIDs.count].id,
                performedAt: .now, setNumber: index, weight: 100, reps: 5, rpe: nil,
                isWarmup: false, isComplete: true
            )
        }
        repository.customTrainingExercises = catalog
        let appState = AppState(repository: repository)
        let week = repository.workoutWeeks[0]
        _ = appState.programWeekPresentation(for: week)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = appState.programWeekPresentation(for: week)
            }
        }
    }

    @MainActor
    func testProgramWeekPresentationInvalidatesForProgramAndWorkoutChanges() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let week = WorkoutWeek(
            id: UUID(), planID: UUID(), phaseID: UUID(), weekNumber: 1, title: "Week 1", notes: ""
        )
        let session = WorkoutSession(
            id: UUID(), weekID: week.id, day: "Monday", name: "Upper", order: 0, notes: ""
        )
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "bench", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 3, reps: "5", restSeconds: 120,
            order: 0, notes: "", targetRIR: 2
        )
        repository.workoutWeeks = [week]
        repository.workoutSessions = [session]
        repository.workoutPrescriptions = [prescription]
        let appState = AppState(repository: repository)

        let initial = appState.programWeekPresentation(for: week)
        XCTAssertEqual(initial.prescriptionsBySessionID[session.id]?.count, 1)
        XCTAssertTrue(initial.completedPrescriptionIDs.isEmpty)
        XCTAssertEqual(initial.completedSessionCount, 0)
        XCTAssertEqual(initial.plannedSetCount, 3)
        XCTAssertEqual(initial.completedSetCount, 0)

        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: prescription.id, performedAt: .now, setNumber: 1,
            weight: 100, reps: 5, rpe: 8, isWarmup: false, isComplete: true
        )]
        let completed = appState.programWeekPresentation(for: week)
        XCTAssertFalse(completed.completedPrescriptionIDs.contains(prescription.id))
        XCTAssertEqual(completed.completedSetCount, 1)
        XCTAssertEqual(completed.rirSummary?.target, 2)
        XCTAssertEqual(completed.rirSummary?.estimated, 2)
        XCTAssertEqual(completed.rirSummary?.setCount, 1)

        let completedWorkoutID = UUID()
        let completedExerciseID = UUID()
        repository.workoutSetLogs = []
        repository.completedWorkouts = [CompletedWorkout(
            id: completedWorkoutID,
            source: .planned,
            sourceSessionID: session.id,
            sourcePlanID: week.planID,
            name: session.name,
            dayLabel: session.day,
            startedAt: .now,
            completedAt: .now,
            duration: 1_800,
            effort: 3,
            notes: "",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [WorkoutExerciseSnapshot(
                id: completedExerciseID,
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
                targetRIR: 2
            )],
            sets: [1, 2].map { setNumber in
                WorkoutSetLog(
                    id: UUID(), prescriptionID: completedExerciseID, performedAt: .now, setNumber: setNumber,
                    weight: 100, reps: 5, rpe: setNumber == 1 ? 8 : 9, isWarmup: false, isComplete: true,
                    workoutID: completedWorkoutID
                )
            },
            linkedSubmissionIDs: []
        )]
        let completedFromHistory = appState.programWeekPresentation(for: week)
        XCTAssertFalse(completedFromHistory.completedPrescriptionIDs.contains(prescription.id))
        XCTAssertEqual(completedFromHistory.completion, 0)
        XCTAssertEqual(completedFromHistory.completedSessionCount, 0)
        XCTAssertEqual(completedFromHistory.completedSetCount, 2)
        let secondPartialID = UUID()
        var secondPartial = repository.completedWorkouts[0]
        secondPartial.id = secondPartialID
        secondPartial.sets = [WorkoutSetLog(
            id: UUID(), prescriptionID: completedExerciseID, performedAt: .now, setNumber: 3,
            weight: 100, reps: 5, rpe: 8, isWarmup: false, isComplete: true, workoutID: secondPartialID
        )]
        repository.completedWorkouts.append(secondPartial)
        let splitAcrossSessions = appState.programWeekPresentation(for: week)
        XCTAssertFalse(splitAcrossSessions.completedPrescriptionIDs.contains(prescription.id))
        repository.completedWorkouts[0].sets.append(WorkoutSetLog(
            id: UUID(), prescriptionID: completedExerciseID, performedAt: .now, setNumber: 3,
            weight: 100, reps: 5, rpe: 8, isWarmup: false, isComplete: true, workoutID: completedWorkoutID
        ))
        let completeFromOneSession = appState.programWeekPresentation(for: week)
        XCTAssertTrue(completeFromOneSession.completedPrescriptionIDs.contains(prescription.id))
        XCTAssertEqual(completeFromOneSession.completedSessionCount, 1)
        XCTAssertEqual(completedFromHistory.rirSummary?.target, 2)
        XCTAssertEqual(completedFromHistory.rirSummary?.estimated, 1.5)
        XCTAssertEqual(completedFromHistory.rirSummary?.setCount, 2)

        let secondPrescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "squat", exerciseName: "Squat",
            bodyPart: "Legs", equipment: "Barbell", sets: 3, reps: "5", restSeconds: 120,
            order: 1, notes: ""
        )
        repository.workoutPrescriptions.append(secondPrescription)
        let updated = appState.programWeekPresentation(for: week)
        XCTAssertEqual(updated.prescriptionsBySessionID[session.id]?.count, 2)
        XCTAssertEqual(updated.completedSessionCount, 0)
        XCTAssertEqual(updated.plannedSetCount, 6)
        XCTAssertEqual(updated.completedSetCount, 3)
    }

    @MainActor
    func testRepeatedCompletedWorkoutDetailPreparationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var workout = makeCompletedWorkout(completedAt: .now)
        for exerciseIndex in 0..<40 {
            let exerciseID = UUID()
            workout.exercises.append(WorkoutExerciseSnapshot(
                id: exerciseID, sourcePrescriptionID: nil, exerciseID: "exercise_\(exerciseIndex)",
                exerciseName: "Exercise \(exerciseIndex)", bodyPart: "Full Body", equipment: "Barbell",
                targetSets: 10, targetReps: "5", restSeconds: 120, order: exerciseIndex, notes: "",
                rankingExerciseID: nil
            ))
            for setNumber in 1...10 {
                workout.sets.append(WorkoutSetLog(
                    id: UUID(), prescriptionID: exerciseID, performedAt: workout.completedAt,
                    setNumber: setNumber, weight: 100, reps: 5, rpe: nil, isWarmup: false,
                    isComplete: true, workoutID: workout.id, recordedUnit: .pounds
                ))
            }
        }
        repository.completedWorkouts = [workout]
        let catalog = (0..<5_000).map { index in
            TrainingExerciseCatalogItem(
                id: "exercise_\(index)", name: "Exercise \(index)", bodyPart: "Full Body",
                workoutCategory: "Strength", defaultSets: 3, defaultReps: "5", symbolName: "dumbbell.fill"
            )
        }
        repository.customTrainingExercises = catalog
        let store = TrainingProgressStore(repository: repository)
        _ = store.completedWorkoutPresentation(
            for: workout.id,
            fallback: workout,
            catalog: catalog,
            customTrainingExercisesRevision: repository.customTrainingExercisesRevision
        )
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = store.completedWorkoutPresentation(
                    for: workout.id,
                    fallback: workout,
                    catalog: catalog,
                    customTrainingExercisesRevision: repository.customTrainingExercisesRevision
                )
            }
        }
    }

    @MainActor
    func testCompletedWorkoutPresentationInvalidatesWhenWorkoutChanges() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = makeCompletedWorkout(completedAt: .now)
        repository.completedWorkouts = [workout]
        let store = TrainingProgressStore(repository: repository)

        let initial = store.completedWorkoutPresentation(
            for: workout.id,
            fallback: workout,
            catalog: [],
            customTrainingExercisesRevision: repository.customTrainingExercisesRevision
        )
        XCTAssertTrue(initial.workout.notes.isEmpty)

        repository.completedWorkouts[0].notes = "Updated after editing"
        let updated = store.completedWorkoutPresentation(
            for: workout.id,
            fallback: workout,
            catalog: [],
            customTrainingExercisesRevision: repository.customTrainingExercisesRevision
        )
        XCTAssertEqual(updated.workout.notes, "Updated after editing")
    }

    @MainActor
    func testTodayPlateauAlertsExcludeOldHistoryAndRecoverySessions() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        let store = TrainingProgressStore(repository: repository)
        repository.completedWorkouts = [-42, -41, -40].map { day in
            makeExerciseHistoryWorkout(completedAt: now.addingTimeInterval(Double(day) * 86_400), unit: .kilograms,
                                       sets: [(100, 5, false, true)])
        }
        XCTAssertTrue(store.plateauInsights.isEmpty)
        repository.completedWorkouts = [-3, -2, -1].map { day in
            makeExerciseHistoryWorkout(completedAt: now.addingTimeInterval(Double(day) * 86_400), unit: .kilograms,
                                       sets: [(100, 5, false, true)])
        }
        XCTAssertEqual(store.plateauInsights.count, 1)
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        let plan = repository.startWorkoutProgram(template: template, startDate: now.addingTimeInterval(-30 * 86_400),
                                                  scheduledWeekdays: template.sessions.map(\.dayIndex), method: .adaptive,
                                                  preferredUnit: .kilograms, trainingMaxKilograms: [:])
        let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 4 })
        let session = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == week.id })
        repository.completedWorkouts[0].sourceSessionID = session.id
        repository.completedWorkouts[0].sourcePlanID = plan.id
        XCTAssertTrue(store.plateauInsights.isEmpty)
    }

    @MainActor
    func testStrengthRecordsAndStallsRejectHighRepAndInvalidEstimates() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        repository.completedWorkouts = (1...3).map { day in
            makeExerciseHistoryWorkout(completedAt: now.addingTimeInterval(Double(-day) * 86_400), unit: .kilograms,
                sets: [(100, 5, false, true), (1_000, 15, false, true), (.infinity, 5, false, true)])
        }
        let store = TrainingProgressStore(repository: repository)
        let expected = RankingCalculator.epleyOneRepMax(weight: 100, repetitions: 5)
        XCTAssertEqual(try XCTUnwrap(store.exerciseRecords(for: "barbell_bench_press").bestEstimatedOneRepMaxKilograms), expected, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(store.exerciseHistory(for: "barbell_bench_press").first?.estimatedOneRepMaxKilograms), expected, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(store.plateauInsights.first?.latestPerformance.estimatedOneRepMaxKilograms), expected, accuracy: 0.001)
        XCTAssertEqual(store.exerciseRecords(for: "barbell_bench_press").mostRepetitions, 15)
        repository.completedWorkouts = [makeExerciseHistoryWorkout(completedAt: now, unit: .kilograms, sets: [(100, 15, false, true)])]
        XCTAssertNil(store.exerciseRecords(for: "barbell_bench_press").bestEstimatedOneRepMaxKilograms)
        XCTAssertTrue(store.plateauInsights.isEmpty)
    }

    @MainActor
    func testStrengthBodyweightUsesLatestValidReadingAndInvalidatesTiers() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        let store = TrainingProgressStore(repository: repository)
        repository.bodyweightEntries = []
        XCTAssertEqual(store.strengthBodyweightPounds(), repository.currentProfile.bodyweightPounds)
        repository.completedWorkouts = [makeExerciseHistoryWorkout(completedAt: now, unit: .kilograms, sets: [(100, 5, false, true)])]
        func entry(_ days: Int, _ actual: Double?) -> BodyweightEntry {
            BodyweightEntry(id: UUID(), week: 1, targetDate: now.addingTimeInterval(Double(days) * 86_400), actual: actual, notes: "")
        }
        repository.bodyweightEntries = [entry(-3, 200), entry(-2, nil), entry(-1, .infinity), entry(1, 300)]
        XCTAssertEqual(store.strengthBodyweightPounds(), 200)
        let before = try XCTUnwrap(store.strengthTierSummary.liftProgress.first { $0.exerciseID == "bench" }).bodyweightMultiple
        repository.bodyweightEntries.append(entry(0, 180))
        XCTAssertEqual(store.strengthBodyweightPounds(), 180)
        let after = try XCTUnwrap(store.strengthTierSummary.liftProgress.first { $0.exerciseID == "bench" }).bodyweightMultiple
        XCTAssertGreaterThan(after, before)
    }

    @MainActor
    func testDemoLeaderboardRefreshPreservesUnmarkedLiftsWithoutDuplicates() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let currentMarker = "[demo:leaderboard-100-v3]"
        var unmarkedLift = repository.lifts[0]
        unmarkedLift.id = UUID()
        unmarkedLift.caption = "Logged independently of the demo seed"
        repository.lifts.append(unmarkedLift)
        let originalIDs = Set(repository.lifts.map(\.id))
        let unmarkedIDs = Set(repository.lifts.filter { !$0.caption.contains("[demo:leaderboard-") }.map(\.id))
        for index in repository.lifts.indices where repository.lifts[index].caption == currentMarker {
            let isBaseline = repository.lifts[index].id.uuidString.hasPrefix("D1100000")
            repository.lifts[index].caption = isBaseline ? "[demo:leaderboard-history-v2]" : "[demo:leaderboard-100-v2]"
        }
        repository.seedDemoLeaderboardDataIfNeeded()
        XCTAssertEqual(Set(repository.lifts.map(\.id)), originalIDs)
        XCTAssertTrue(unmarkedIDs.isSubset(of: Set(repository.lifts.map(\.id))))
        let reseededLifts = repository.lifts.filter { $0.caption == currentMarker }
        XCTAssertEqual(reseededLifts.filter { $0.id.uuidString.hasPrefix("D1000000") }.count, 100)
        XCTAssertEqual(reseededLifts.filter { $0.id.uuidString.hasPrefix("D1100000") }.count, 100)
        XCTAssertEqual(repository.lifts.count, originalIDs.count)
        XCTAssertFalse(repository.profiles.contains { $0.displayName.hasPrefix("Demo Lifter") })
        repository.seedDemoLeaderboardDataIfNeeded()
        XCTAssertEqual(repository.lifts.count, originalIDs.count)
    }

    @MainActor
    func testDemoStrengthHistoryPopulatesAllTrendStatesWithoutDuplicates() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let reference = Date(timeIntervalSince1970: 1_900_400_000)
        _ = repository.seedDemoProgramHistoryIfNeeded(referenceDate: reference)
        let originalIDs = Set(repository.completedWorkouts.map(\.id))
        repository.seedDemoStrengthTrendsIfNeeded(referenceDate: reference)
        let store = TrainingProgressStore(repository: repository)
        let trends = Dictionary(uniqueKeysWithValues: store.recentStrengthTrends(referenceDate: reference).map { ($0.exerciseID, $0.status) })
        XCTAssertEqual(trends["barbell_bench_press"], .improving)
        XCTAssertEqual(trends["dumbbell_bent_over_row"], .steady)
        XCTAssertEqual(trends["dumbbell_romanian_deadlift"], .declining)
        XCTAssertEqual(trends["dumbbell_hammer_curl"], .improving)
        XCTAssertEqual(trends["dumbbell_front_squat"], .insufficient)
        XCTAssertTrue(originalIDs.isSubset(of: Set(repository.completedWorkouts.map(\.id))))
        XCTAssertEqual(repository.completedWorkouts.count, originalIDs.count + 24)
        for (id, direction) in [("barbell_bench_press", 1.0), ("dumbbell_romanian_deadlift", -1.0)] {
            let points = store.recentExerciseTrend(for: id, referenceDate: reference, days: 90)
            XCTAssertGreaterThanOrEqual(points.count, 12)
            let previous = ExerciseProgressSeries.estimatedOneRepMax(try XCTUnwrap(points.first))
            let latest = ExerciseProgressSeries.estimatedOneRepMax(try XCTUnwrap(points.last))
            XCTAssertGreaterThan((latest - previous) * direction, 0)
        }
        let benchHistory = store.recentExerciseTrend(for: "barbell_bench_press", referenceDate: reference, days: 90)
        XCTAssertGreaterThan(benchHistory.count, 20)
        for (previous, next) in zip(benchHistory, benchHistory.dropFirst()) {
            let earlier = ExerciseProgressSeries.estimatedOneRepMax(previous)
            let later = ExerciseProgressSeries.estimatedOneRepMax(next)
            XCTAssertLessThan(abs(later / earlier - 1), 0.05, "Seeded histories must agree on bench loads and units")
        }
        let seededIDs = Set(repository.completedWorkouts.map(\.id))
        repository.seedDemoStrengthTrendsIfNeeded(referenceDate: reference)
        XCTAssertEqual(Set(repository.completedWorkouts.map(\.id)), seededIDs)
        repository.seedDemoStrengthTrendsIfNeeded(referenceDate: reference.addingTimeInterval(86_400))
        XCTAssertEqual(repository.completedWorkouts.count, originalIDs.count + 24)
        XCTAssertTrue(originalIDs.isSubset(of: Set(repository.completedWorkouts.map(\.id))))
    }

    @MainActor
    func testRecentStrengthTrendsDetectDeclineDespiteAnOldPersonalBest() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let reference = Date(timeIntervalSince1970: 1_900_400_000)
        func workout(_ days: Int, weight: Double, unit: UnitSystem = .kilograms) -> CompletedWorkout {
            makeExerciseHistoryWorkout(completedAt: calendar.date(byAdding: .day, value: days, to: reference)!, unit: unit,
                                       sets: [(weight, 5, false, true), (1_000, 5, true, true), (1_000, 5, false, false), (1_000, 15, false, true)])
        }
        let recent = workout(-2, weight: RankingCalculator.kilogramsToPounds(80), unit: .pounds)
        var timed = workout(-1, weight: 1_000)
        timed.exercises[0].trackingType = "Time"
        repository.completedWorkouts = [
            workout(-60, weight: 200), workout(-24, weight: 100), workout(-18, weight: 100),
            workout(-8, weight: 80), workout(-8, weight: 60), recent, timed, workout(1, weight: 1_000)
        ]
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let trend = try XCTUnwrap(store.recentStrengthTrends(referenceDate: reference).first)
        XCTAssertEqual(trend.exerciseID, "barbell_bench_press")
        XCTAssertTrue(trend.primaryMuscles.contains(.chest))
        XCTAssertEqual(trend.earlierDayCount, 2)
        XCTAssertEqual(trend.recentDayCount, 2)
        XCTAssertEqual(trend.status, .declining)
        XCTAssertEqual(try XCTUnwrap(trend.changeFraction), -0.2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(trend.recentAverageKilograms), RankingCalculator.epleyOneRepMax(weight: 80, repetitions: 5), accuracy: 0.001)
        repository.completedWorkouts.removeAll { $0.id == recent.id }
        XCTAssertEqual(store.recentStrengthTrends(referenceDate: reference).first?.status, .insufficient)
        var improved = recent
        for index in improved.sets.indices where !improved.sets[index].isWarmup && improved.sets[index].isComplete && improved.sets[index].reps == 5 {
            improved.sets[index].weight = 120
            improved.sets[index].recordedUnit = .kilograms
        }
        repository.completedWorkouts.append(improved)
        XCTAssertEqual(store.recentStrengthTrends(referenceDate: reference).first?.status, .steady)
    }

    @MainActor
    func testRecentStrengthTrendsUseCalendarBoundariesAndExcludeRecoveryWeeks() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let reference = Date(timeIntervalSince1970: 1_900_400_000)
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        let plan = repository.startWorkoutProgram(template: template, startDate: reference.addingTimeInterval(-30 * 86_400),
                                                  scheduledWeekdays: template.sessions.map(\.dayIndex), method: .adaptive,
                                                  preferredUnit: .kilograms, trainingMaxKilograms: [:])
        let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 4 })
        let session = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == week.id })
        var recovery = makeExerciseHistoryWorkout(completedAt: reference.addingTimeInterval(-86_400), unit: .kilograms, sets: [(20, 5, false, true)])
        recovery.sourceSessionID = session.id
        recovery.sourcePlanID = plan.id
        repository.completedWorkouts = [-27, -14, -13, 0].map { days in
            makeExerciseHistoryWorkout(completedAt: calendar.date(byAdding: .day, value: days, to: reference)!, unit: .kilograms,
                                       sets: [(days < -13 ? 100 : 110, 5, false, true)])
        } + [recovery]
        let trend = try XCTUnwrap(TrainingProgressStore(repository: repository, calendar: calendar).recentStrengthTrends(referenceDate: reference).first)
        XCTAssertEqual(trend.earlierDayCount, 2)
        XCTAssertEqual(trend.recentDayCount, 2)
        XCTAssertEqual(trend.status, .improving)
        XCTAssertEqual(try XCTUnwrap(trend.changeFraction), 0.1, accuracy: 0.001)
    }

    @MainActor
    func testStrengthAttentionRecognizesCatalogIDsAndIgnoresOldStalls() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let reference = Date(timeIntervalSince1970: 1_900_400_000)
        repository.completedWorkouts = [-2, -1, 0].map { days in
            makeExerciseHistoryWorkout(completedAt: reference.addingTimeInterval(Double(days) * 86_400), unit: .kilograms,
                                       sets: [(100, 5, false, true)])
        }
        let store = TrainingProgressStore(repository: repository)
        let insights = store.strengthAttentionInsights(summary: store.strengthTierSummary, referenceDate: reference)
        XCTAssertTrue(insights.contains { $0.id == "plateau-barbell_bench_press" })
        repository.completedWorkouts.append(makeExerciseHistoryWorkout(completedAt: reference.addingTimeInterval(86_400), unit: .kilograms,
                                                                       sets: [(500, 5, false, true)]))
        XCTAssertTrue(store.strengthAttentionInsights(summary: store.strengthTierSummary, referenceDate: reference)
            .contains { $0.id == "plateau-barbell_bench_press" })
        XCTAssertFalse(store.strengthAttentionInsights(summary: store.strengthTierSummary, referenceDate: reference.addingTimeInterval(40 * 86_400))
            .contains { $0.id.hasPrefix("plateau-") })
        repository.completedWorkouts = Array(repository.completedWorkouts.prefix(2)).map { original in
            var workout = original
            workout.exercises[0].rankingExerciseID = nil
            return workout
        }
        XCTAssertFalse(store.strengthAttentionInsights(summary: store.strengthTierSummary, referenceDate: reference)
            .contains { $0.id == "frequency-bench" })
    }

    func testEstimatedMaxSeriesRejectsUnsupportedAndInvalidSets() {
        let date = Date()
        let valid = ExerciseProgressPoint(id: UUID(), date: date, weight: 100, reps: 5, unit: .kilograms)
        let points = [valid,
                      ExerciseProgressPoint(id: UUID(), date: date, weight: 1_000, reps: 15, unit: .kilograms),
                      ExerciseProgressPoint(id: UUID(), date: date, weight: .infinity, reps: 5, unit: .kilograms),
                      ExerciseProgressPoint(id: UUID(), date: date, weight: -1, reps: 5, unit: .kilograms)]
        XCTAssertEqual(ExerciseProgressSeries.dailyHighestEstimatedOneRepMax(from: points).map(\.id), [valid.id])
    }

    @MainActor
    func testTrainingProgressStoreOwnsNormalizedHistoryVolumeStreakAndPlateaus() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let previousWeekStart = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: .now)?.start)
        let latestDate = try XCTUnwrap(calendar.date(byAdding: .day, value: -4, to: previousWeekStart))
            .addingTimeInterval(12 * 60 * 60)
        let volumePlanID = UUID()
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let startingVolume = store.volumeByBodyPart(
            planID: volumePlanID,
            preferredUnit: .pounds
        )[bench.bodyPart] ?? 0

        for dayOffset in stride(from: 2, through: 0, by: -1) {
            let startedAt = calendar.date(byAdding: .day, value: -dayOffset, to: latestDate)!
            _ = try XCTUnwrap(repository.startFreestyleWorkout(
                name: "Bench Training",
                gymID: nil,
                bodyweight: 200,
                unit: .pounds,
                at: startedAt
            ))
            repository.addExercisesToActiveWorkout([bench])
            var log = try XCTUnwrap(repository.workoutSetLogs.first {
                $0.workoutID == repository.activeWorkout?.id
            })
            log.weight = 100
            log.reps = 5
            log.isComplete = true
            repository.updateWorkoutSetLog(log)
            _ = try XCTUnwrap(repository.finishActiveWorkout(
                effort: 3,
                notes: "",
                at: startedAt.addingTimeInterval(1_800)
            ))
        }

        let history = store.exerciseHistory(for: bench.id)
        let records = store.exerciseRecords(for: bench.id)
        let progressPoints = store.exerciseProgressPoints(for: bench.id, preferredUnit: .pounds)
        let kilograms = RankingCalculator.poundsToKilograms(100)

        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(progressPoints.count, 3)
        XCTAssertEqual(progressPoints.last?.weight ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(Set(progressPoints.compactMap(\.workoutID)), Set(history.map(\.workout.id)))
        XCTAssertEqual(store.exerciseProgressPoints(for: bench.id, preferredUnit: .pounds), progressPoints)
        XCTAssertEqual(history.first?.bestWeightKilograms ?? 0, kilograms, accuracy: 0.001)
        XCTAssertEqual(history.first?.sessionVolumeKilograms ?? 0, kilograms * 5, accuracy: 0.001)
        XCTAssertEqual(records.heaviestWeightKilograms ?? 0, kilograms, accuracy: 0.001)
        XCTAssertEqual(records.bestSetVolumeKilograms ?? 0, kilograms * 5, accuracy: 0.001)
        XCTAssertEqual(records.mostRepetitions, 5)
        XCTAssertEqual(
            (store.volumeByBodyPart(planID: volumePlanID, preferredUnit: .pounds)[bench.bodyPart] ?? 0) - startingVolume,
            1_500,
            accuracy: 0.001
        )
        XCTAssertEqual(store.workoutStreak(referenceDate: latestDate.addingTimeInterval(1_800)), 1)
        XCTAssertEqual(store.lastCompletedWorkoutDate(), latestDate.addingTimeInterval(1_800))
        XCTAssertEqual(store.plateauInsights.first?.exerciseID, bench.id)
        XCTAssertEqual(store.plateauInsights.first?.performances.count, 3)

        let draftBodyweight = BodyweightEntry.draftForToday(
            entries: store.bodyweightEntries,
            currentBodyweightPounds: 200,
            calendar: calendar,
            now: latestDate
        )
        store.updateBodyweight(draftBodyweight)
        var bodyweight = try XCTUnwrap(store.bodyweightEntries.first(where: { $0.id == draftBodyweight.id }))
        bodyweight.actual = 201
        bodyweight.notes = "Store test"
        store.updateBodyweight(bodyweight)
        XCTAssertEqual(store.bodyweightEntries.first(where: { $0.id == bodyweight.id }), bodyweight)
        repository.strainEntries = [StrainEntry(strain: 5)]
        repository.injuryEntries = [InjuryEntry(area: "Knee", description: "Private", intensity: 3)]

        repository.currentProfile.id = UUID()
        XCTAssertTrue(store.bodyweightEntries.isEmpty)
        XCTAssertTrue(store.strainEntries.isEmpty)
        XCTAssertTrue(store.injuryEntries.isEmpty)
    }

    @MainActor
    func testTrainingProgressVolumeGroupsBodyPartAliasesByResolvedMuscle() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var workout = makeCompletedWorkout(completedAt: .now)
        workout.exercises[0].bodyPart = "Chest/Triceps"
        workout.exercises[0].muscleProfile = nil

        let secondExerciseID = UUID()
        var secondExercise = workout.exercises[0]
        secondExercise.id = secondExerciseID
        secondExercise.exerciseID = "machine_chest_press"
        secondExercise.exerciseName = "Machine Chest Press"
        secondExercise.bodyPart = "Chest"
        secondExercise.order = 1
        secondExercise.rankingExerciseID = nil
        workout.exercises.append(secondExercise)

        var secondSet = try XCTUnwrap(workout.sets.first)
        secondSet.id = UUID()
        secondSet.prescriptionID = secondExerciseID
        workout.sets.append(secondSet)
        repository.completedWorkouts = [workout]

        let totals = TrainingProgressStore(repository: repository).volumeByBodyPart(
            planID: UUID(),
            preferredUnit: .pounds
        )

        XCTAssertEqual(totals.count, 1)
        XCTAssertEqual(totals["Chest"], 2_250)
    }

    @MainActor
    func testTrainingProgressVolumeHandlesDuplicateExerciseCatalogIDs() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        repository.customTrainingExercises = [bench]
        repository.completedWorkouts = [makeCompletedWorkout(completedAt: .now)]

        let totals = TrainingProgressStore(repository: repository).volumeByBodyPart(
            planID: UUID(),
            preferredUnit: .pounds
        )

        XCTAssertEqual(totals["Chest"], 1_125)
    }

    @MainActor
    func testRecoverySummariesCacheAndInvalidateWithWorkoutHistory() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let referenceDate = Date(timeIntervalSince1970: 1_900_000_020)
        var workout = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-7_200))
        workout.exercises[0].muscleProfile = ExerciseMuscleProfile(
            primary: [.chest, .triceps],
            secondary: [],
            orientation: .front
        )
        workout.sets.append(contentsOf: (2...4).map { setNumber in
            var set = workout.sets[0]
            set.id = UUID()
            set.setNumber = setNumber
            return set
        })
        repository.completedWorkouts = [workout]
        let store = TrainingProgressStore(repository: repository)

        let initial = store.recoverySummaries(referenceDate: referenceDate)
        XCTAssertEqual(initial.count, 2)
        XCTAssertEqual(initial.first { $0.muscle == .chest }?.setCount, 4)
        XCTAssertEqual(initial.first { $0.muscle == .chest }?.hoursSinceTraining, 2)
        XCTAssertEqual(store.recoverySummaries(referenceDate: referenceDate), initial)

        repository.completedWorkouts[0].sets.removeLast()

        XCTAssertEqual(
            store.recoverySummaries(referenceDate: referenceDate).first { $0.muscle == .chest }?.setCount,
            3
        )
    }

    @MainActor
    func testPlannedMuscleWorkloadCreditsMatchingPrimarySetsOnly() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let interval = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: date))
        let weekID = UUID()
        let session = WorkoutSession(id: UUID(), weekID: weekID, day: "Monday", name: "Upper", order: 0, notes: "")
        var rest = session
        rest.id = UUID()
        rest.outcome = .rest
        let profile = ExerciseMuscleProfile(primary: [.chest, .chest], secondary: [.triceps], orientation: .front)
        let press = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: "barbell_bench_press", exerciseName: "Bench Press",
            bodyPart: "Chest", equipment: "Barbell", sets: 3, reps: "5", restSeconds: 120, order: 0, notes: "",
            muscleProfile: profile
        )
        var restPress = press
        restPress.id = UUID()
        restPress.sessionID = rest.id
        repository.workoutPrescriptions = [press, restPress]
        var workout = makeCompletedWorkout(completedAt: date)
        workout.sourceSessionID = session.id
        workout.exercises[0].sourcePrescriptionID = press.id
        workout.exercises[0].muscleProfile = profile
        var warmup = workout.sets[0]
        warmup.id = UUID()
        warmup.setNumber = 2
        warmup.isWarmup = true
        var incomplete = workout.sets[0]
        incomplete.id = UUID()
        incomplete.setNumber = 3
        incomplete.isComplete = false
        workout.sets += [warmup, incomplete]
        var repeated = workout
        repeated.id = UUID()
        var freestyle = workout
        freestyle.id = UUID()
        freestyle.sourceSessionID = nil
        freestyle.sets[2].isComplete = true
        repository.completedWorkouts = [workout, repeated, freestyle]

        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let workload = store.plannedMuscleWorkload(for: [session, rest], in: interval)
        XCTAssertEqual(workload[.chest]?.plannedSets, 3)
        XCTAssertEqual(workload[.chest]?.completedSets, 1)
        XCTAssertEqual(workload[.chest]?.trainingDays.count, 1)
        XCTAssertNil(workload[.triceps])

        workout.exercises[0].muscleProfile = ExerciseMuscleProfile(primary: [.frontDelts], secondary: [.chest], orientation: .front)
        repository.completedWorkouts = [workout, freestyle]
        XCTAssertEqual(store.plannedMuscleWorkload(for: [session], in: interval)[.chest]?.completedSets, 0)
    }

    @MainActor
    func testWeeklyWorkingSetsByMuscleCountsCompletedWorkingSetsOnly() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 12))!
        var workout = makeCompletedWorkout(completedAt: referenceDate)
        workout.exercises[0].muscleProfile = ExerciseMuscleProfile(
            primary: [.chest, .triceps, .chest],
            secondary: [.frontDelts],
            orientation: .front
        )
        var warmup = workout.sets[0]
        warmup.id = UUID()
        warmup.setNumber = 2
        warmup.isWarmup = true
        var incomplete = workout.sets[0]
        incomplete.id = UUID()
        incomplete.setNumber = 3
        incomplete.isComplete = false
        workout.sets.append(contentsOf: [warmup, incomplete])
        var previousWeekWorkout = makeCompletedWorkout(
            completedAt: calendar.date(byAdding: .day, value: -7, to: referenceDate)!
        )
        previousWeekWorkout.exercises[0].muscleProfile = workout.exercises[0].muscleProfile
        repository.completedWorkouts = [workout, previousWeekWorkout]

        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let weeks = store.weeklyWorkingSetsByMuscle(referenceDate: referenceDate)

        XCTAssertEqual(weeks.count, 4)
        XCTAssertEqual(weeks[2].counts[.chest], 1)
        XCTAssertEqual(weeks[2].counts[.triceps], 1)
        XCTAssertNil(weeks[2].counts[.frontDelts])
        XCTAssertEqual(weeks[2].secondaryCounts[.frontDelts], 1)
        XCTAssertEqual(weeks[3].counts[.chest], 1)
        XCTAssertEqual(weeks[2].weekStart, calendar.dateInterval(of: .weekOfYear, for: previousWeekWorkout.completedAt)?.start)
        XCTAssertEqual(weeks[3].weekStart, calendar.dateInterval(of: .weekOfYear, for: referenceDate)?.start)
    }

    @MainActor
    func testMuscleWorkloadDeduplicatesChestAndTrainingDaysAtWeekBoundary() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 12))!
        let start = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: referenceDate)?.start)
        var workouts = [start.addingTimeInterval(-1), start, start.addingTimeInterval(3_600)].map(makeCompletedWorkout)
        for index in workouts.indices {
            workouts[index].exercises[0].muscleProfile = ExerciseMuscleProfile(
                primary: [.chest, .upperChest, .lowerChest, .triceps],
                secondary: [.upperChest, .frontDelts, .frontDelts], orientation: .front
            )
        }
        repository.completedWorkouts = workouts
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let weeks = store.weeklyWorkingSetsByMuscle(referenceDate: referenceDate)

        XCTAssertEqual(weeks[2].counts[.chest], 1)
        XCTAssertEqual(weeks[3].counts[.chest], 2)
        XCTAssertNil(weeks[3].counts[.upperChest])
        XCTAssertNil(weeks[3].secondaryCounts[.chest])
        XCTAssertEqual(weeks[3].secondaryCounts[.frontDelts], 2)
        XCTAssertEqual(weeks[3].trainingDays[.chest], 1)
        XCTAssertEqual(weeks[3].completedSetCount, 2)
        XCTAssertEqual(weeks[3].trainingDayCount, 1)
        XCTAssertFalse(weeks[1].hasHistory)
        XCTAssertTrue(weeks[2].hasHistory)
        XCTAssertFalse(weeks[2].hasFullHistory)
        XCTAssertTrue(weeks[3].hasFullHistory)
        XCTAssertEqual(store.weeklyWorkingSetsByMuscle(referenceDate: referenceDate), weeks)
        repository.completedWorkouts.removeLast()
        XCTAssertEqual(store.weeklyWorkingSetsByMuscle(referenceDate: referenceDate).last?.counts[.chest], 1)
    }

    @MainActor
    func testMuscleContributionsMatchPrimaryAndSecondaryTotalsAndSelectedWeek() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 12))!
        var workout = makeCompletedWorkout(completedAt: referenceDate)
        workout.exercises[0].muscleProfile = ExerciseMuscleProfile(
            primary: [.upperChest, .chest], secondary: [.triceps, .frontDelts], orientation: .front
        )
        var warmup = workout.sets[0]
        warmup.id = UUID()
        warmup.isWarmup = true
        workout.sets.append(warmup)
        var incomplete = workout.sets[0]
        incomplete.id = UUID()
        incomplete.isComplete = false
        workout.sets.append(incomplete)
        let previous = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-7 * 86_400))
        repository.completedWorkouts = [workout, previous]
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        let chest = store.muscleContributions(for: .chest, referenceDate: referenceDate)
        let triceps = store.muscleContributions(for: .triceps, referenceDate: referenceDate)

        XCTAssertEqual(chest.map(\.workout.id), [workout.id])
        XCTAssertEqual(chest.first?.sets.count, 1)
        XCTAssertEqual(chest.first?.isPrimary, true)
        XCTAssertEqual(triceps.first?.isPrimary, false)
        XCTAssertEqual(triceps.first?.sets.count, 1)
        let week = store.weeklyWorkingSetsByMuscle(referenceDate: referenceDate).last
        XCTAssertEqual(week?.counts[.chest], chest.reduce(0) { $0 + $1.sets.count })
        XCTAssertEqual(week?.secondaryCounts[.triceps], triceps.reduce(0) { $0 + $1.sets.count })
        XCTAssertEqual(store.muscleContributions(for: .chest, referenceDate: previous.completedAt).first?.workout.id, previous.id)
    }

    @MainActor
    func testMuscleAttentionExcludesPartialHistoryAndRanksLargestDifferences() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 12))!
        var arms = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-7 * 86_400))
        arms.exercises[0].muscleProfile = ExerciseMuscleProfile(primary: [.biceps], secondary: [], orientation: .front)
        arms.sets = (1...20).map { number in
            var set = arms.sets[0]
            set.id = UUID()
            set.setNumber = number
            return set
        }
        repository.completedWorkouts = [arms]
        let store = TrainingProgressStore(repository: repository, calendar: calendar)
        XCTAssertTrue(store.muscleAttentionInsights(referenceDate: referenceDate).isEmpty)

        let first = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-28 * 86_400))
        var legs = makeCompletedWorkout(completedAt: referenceDate.addingTimeInterval(-14 * 86_400))
        legs.exercises[0].muscleProfile = ExerciseMuscleProfile(primary: [.quads], secondary: [], orientation: .front)
        legs.sets = (1...8).map { number in
            var set = legs.sets[0]
            set.id = UUID()
            set.setNumber = number
            return set
        }
        var current = arms
        current.id = UUID()
        current.completedAt = referenceDate
        current.exercises[0].muscleProfile = ExerciseMuscleProfile(primary: [.triceps], secondary: [], orientation: .front)
        repository.completedWorkouts = [first, legs, arms, current]
        let insights = store.muscleAttentionInsights(referenceDate: referenceDate)
        XCTAssertEqual(insights.map(\.id), ["emphasis-biceps-triceps", "emphasis-quads-hamstrings"])
        XCTAssertTrue(insights[0].evidence.contains("3 full logged weeks"))
        XCTAssertEqual(
            store.muscleAttentionInsights(referenceDate: arms.completedAt, includeReferenceWeek: true).map(\.id),
            insights.map(\.id)
        )
    }

    @MainActor
    func testRepeatedRecoverySummaryReadPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let referenceDate = Date(timeIntervalSince1970: 1_900_000_020)
        repository.completedWorkouts = (0..<1_000).map { index in
            var workout = makeCompletedWorkout(
                completedAt: referenceDate.addingTimeInterval(-Double(index % 160) * 3_600)
            )
            workout.exercises[0].muscleProfile = ExerciseMuscleProfile(
                primary: [.chest, .triceps, .frontDelts],
                secondary: [],
                orientation: .front
            )
            return workout
        }
        let store = TrainingProgressStore(repository: repository)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for second in 0..<50 {
                _ = store.recoverySummaries(
                    referenceDate: referenceDate.addingTimeInterval(Double(second))
                )
            }
        }
    }

    @MainActor
    func testRecoverySummaryRecalculationPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let referenceDate = Date(timeIntervalSince1970: 1_900_000_020)
        repository.completedWorkouts = (0..<1_000).map { index in
            var workout = makeCompletedWorkout(
                completedAt: referenceDate.addingTimeInterval(-Double(index % 160) * 3_600)
            )
            workout.exercises[0].muscleProfile = ExerciseMuscleProfile(
                primary: [.chest, .triceps, .frontDelts],
                secondary: [],
                orientation: .front
            )
            return workout
        }
        let store = TrainingProgressStore(repository: repository)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for hour in 0..<50 {
                _ = store.recoverySummaries(
                    referenceDate: referenceDate.addingTimeInterval(Double(hour) * 3_600)
                )
            }
        }
    }

    @MainActor
    func testTrainingProgressVolumeExcludesWeightAndTimeSets() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let exerciseStore = ExerciseLibraryStore(repository: repository)
        let carry = try XCTUnwrap(exerciseStore.createCustomExercise(
            name: "Timed Carry",
            bodyPart: "Full Body",
            equipment: "Dumbbell",
            trackingType: "Weight + Time"
        ))
        let startedAt = Date(timeIntervalSince1970: 1_900_400_000)
        _ = try XCTUnwrap(repository.startFreestyleWorkout(
            name: "Carry Conditioning",
            gymID: nil,
            bodyweight: 200,
            unit: .pounds,
            at: startedAt
        ))
        repository.addExercisesToActiveWorkout([carry])
        var log = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == repository.activeWorkout?.id })
        log.weight = 100
        log.reps = 60
        log.isComplete = true
        repository.updateWorkoutSetLog(log)
        let completed = try XCTUnwrap(repository.finishActiveWorkout(
            effort: 3,
            notes: "",
            at: startedAt.addingTimeInterval(1_800)
        ))
        let store = TrainingProgressStore(repository: repository)

        XCTAssertEqual(completed.totalVolume(in: .pounds, catalog: repository.trainingExerciseCatalog), 0)
        XCTAssertEqual(
            store.volumeByBodyPart(planID: completed.sourcePlanID ?? UUID(), preferredUnit: .pounds)[carry.bodyPart] ?? 0,
            0
        )
        XCTAssertTrue(store.plateauInsights.isEmpty)
        XCTAssertEqual(repository.computedStatistics().lifetimeWorkingSetVolume, 0)
        XCTAssertEqual(repository.computedStatistics().totalWorkingSetRepetitions, 0)
        repository.refreshAchievementUnlocks()
        XCTAssertFalse(repository.achievementUnlocks.contains { $0.title == "10,000 kg Lifted Volume" })
    }

    @MainActor
    func testActiveWorkoutStoreProjectsSummaryAndAutomaticCompletion() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])

        let store = ActiveWorkoutStore(repository: repository)
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        var logs = store.setLogs(for: exercise)
        XCTAssertGreaterThanOrEqual(logs.count, 2)

        logs[0].weight = 225
        logs[0].reps = 5
        repository.updateWorkoutSetLog(logs[0])
        repository.updateWorkoutSetLog(WorkoutSetLog(
            id: UUID(),
            prescriptionID: exercise.id,
            performedAt: .now,
            setNumber: 0,
            weight: 135,
            reps: 10,
            rpe: nil,
            isWarmup: false,
            isComplete: false,
            workoutID: store.workout?.id,
            recordedUnit: .pounds
        ))

        XCTAssertTrue(store.attemptAutomaticCompletion(before: logs[1]))
        XCTAssertEqual(store.completedWorkingSets.map(\.id), [logs[0].id])

        repository.updateWorkoutSetLog(WorkoutSetLog(
            id: UUID(),
            prescriptionID: exercise.id,
            performedAt: .now,
            setNumber: 0,
            weight: 135,
            reps: 10,
            rpe: nil,
            isWarmup: true,
            isComplete: true,
            workoutID: store.workout?.id,
            recordedUnit: .pounds
        ))

        let summary = try XCTUnwrap(store.summary())
        XCTAssertEqual(summary.completedExercises, 1)
        XCTAssertEqual(summary.totalSets, 1)
        XCTAssertEqual(summary.totalVolume, 1_125, accuracy: 0.001)
        XCTAssertEqual(summary.bestSet?.id, logs[0].id)
    }

    @MainActor
    func testActiveWorkoutStoreOwnsLifecycleRestTimerAndExerciseOrder() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        let squat = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "back_squat" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench, squat])
        let workoutID = try XCTUnwrap(repository.activeWorkout?.id)

        let pausedAt = Date(timeIntervalSince1970: 1_900_000_000)
        let resumedAt = pausedAt.addingTimeInterval(75)
        var dates = [pausedAt, resumedAt].makeIterator()
        let store = ActiveWorkoutStore(repository: repository) {
            dates.next() ?? resumedAt
        }

        store.pause()
        XCTAssertEqual(store.workout?.pausedAt, pausedAt)
        store.resume()
        XCTAssertNil(store.workout?.pausedAt)
        XCTAssertEqual(try XCTUnwrap(store.workout?.accumulatedPausedTime), 75, accuracy: 0.001)

        let exercises = try XCTUnwrap(store.workout?.exercises)
        let timerEnd = resumedAt.addingTimeInterval(120)
        store.updateRestTimer(endsAt: timerEnd, exerciseID: exercises[0].id)
        store.setAutomaticRestTimerEnabled(false)
        XCTAssertEqual(store.workout?.restTimerEndsAt, timerEnd)
        XCTAssertEqual(store.workout?.restTimerExerciseID, exercises[0].id)
        XCTAssertFalse(try XCTUnwrap(store.workout?.automaticRestTimerEnabled))

        XCTAssertTrue(store.reorderExercises(exercises.reversed().map(\.id)))
        XCTAssertEqual(store.workout?.exercises.map(\.id), exercises.reversed().map(\.id))
        XCTAssertTrue(store.moveExercise(exercises[0], direction: -1))
        XCTAssertEqual(store.workout?.exercises.map(\.id), exercises.map(\.id))

        store.discard()
        XCTAssertNil(store.workout)
        XCTAssertFalse(repository.workoutSetLogs.contains { $0.workoutID == workoutID })
    }

    @MainActor
    func testActiveWorkoutStoreValidatesAndFinishesWithNotificationCleanup() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        let completedAt = Date(timeIntervalSince1970: 1_900_000_500)
        let notifications = TestWorkoutRestNotificationScheduler()
        let store = ActiveWorkoutStore(
            repository: repository,
            now: { completedAt },
            restNotificationScheduler: notifications
        )

        XCTAssertEqual(store.finishReadiness, .unavailable)
        XCTAssertNil(store.finish(effort: 3, notes: "No workout"))
        XCTAssertEqual(notifications.cancelCount, 0)

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        XCTAssertEqual(store.finishReadiness, .empty)
        XCTAssertNil(store.finish(effort: 3, notes: "No completed set"))

        var log = try XCTUnwrap(store.workout.flatMap { workout in
            repository.workoutSetLogs.first { $0.workoutID == workout.id }
        })
        log.weight = 225
        log.reps = 5
        repository.updateWorkoutSetLog(log)
        _ = repository.applyWorkoutSetCompletion(logID: log.id, isComplete: true, source: .manual)

        XCTAssertEqual(
            store.finishReadiness,
            .incomplete(completedSets: 1, plannedSets: bench.defaultSets)
        )

        let completed = try XCTUnwrap(store.finish(effort: 7, notes: "  Strong session  "))
        XCTAssertEqual(completed.completedAt, max(completedAt, completed.startedAt))
        XCTAssertEqual(completed.effort, 5)
        XCTAssertEqual(completed.notes, "Strong session")
        XCTAssertNil(store.finish(effort: 5, notes: "Repeated finish"))
        XCTAssertEqual(repository.completedWorkouts.map(\.id), [completed.id])
        XCTAssertNil(store.workout)
        XCTAssertEqual(store.finishReadiness, .unavailable)
        XCTAssertEqual(notifications.cancelCount, 0)
        store.finishCommitted()
        XCTAssertEqual(notifications.cancelCount, 1)
    }

    @MainActor
    func testActiveWorkoutCompletionPersistsDraftValuesBeforeMarkingSetComplete() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        let store = ActiveWorkoutStore(repository: repository)
        var draft = try XCTUnwrap(store.setLogs(for: try XCTUnwrap(store.workout?.exercises.first)).first)
        draft.weight = 225
        draft.reps = 5

        XCTAssertTrue(store.applySetCompletion(draft, isComplete: true, source: .manual))

        let saved = try XCTUnwrap(repository.workoutSetLogs.first { $0.id == draft.id })
        XCTAssertEqual(saved.weight, 225)
        XCTAssertEqual(saved.reps, 5)
        XCTAssertTrue(saved.isComplete)
    }

    @MainActor
    func testSetCompletionAndUndoSurviveImmediateRepositoryRelaunch() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let store = ActiveWorkoutStore(repository: repository)
        _ = try XCTUnwrap(store.startFreestyle(name: "Completion durability", gymID: nil, bodyweight: 200, unit: .pounds))
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        store.addExercises([bench])
        var log = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == store.workout?.id })
        log.weight = 41.25
        log.reps = 7
        store.updateSet(log)
        repository.persistWorkoutSnapshot()

        _ = store.applySetCompletion(log, isComplete: true, source: .manual)
        let restored = DemoRepository(workoutPersistenceStore: persistence)
        let completed = try XCTUnwrap(restored.workoutSetLogs.first { $0.id == log.id })
        XCTAssertTrue(completed.isComplete)
        XCTAssertEqual(completed.completionSource, .manual)
        XCTAssertEqual(completed.weight, 41.25)
        XCTAssertEqual(completed.reps, 7)

        _ = ActiveWorkoutStore(repository: restored).applySetCompletion(completed, isComplete: false, source: .manual)
        let reopened = DemoRepository(workoutPersistenceStore: persistence)
        let undone = try XCTUnwrap(reopened.workoutSetLogs.first { $0.id == log.id })
        XCTAssertFalse(undone.isComplete)
        XCTAssertNil(undone.completionSource)
        XCTAssertEqual(undone.weight, 41.25)
        XCTAssertEqual(undone.reps, 7)
    }

    @MainActor
    func testActiveWorkoutStoreOwnsSetEditingAndPRHandoff() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])

        let store = ActiveWorkoutStore(repository: repository)
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        var first = try XCTUnwrap(store.setLogs(for: exercise).first)
        first.weight = 225
        first.reps = 5
        store.updateSet(first)
        XCTAssertTrue(store.applySetCompletion(first, isComplete: true, source: .manual))

        let added = try XCTUnwrap(store.addSet(to: exercise))
        XCTAssertEqual(added.setNumber, bench.defaultSets + 1)
        XCTAssertTrue(store.setLogs(for: exercise).contains { $0.id == added.id })

        let candidates = store.prCandidates(existingLifts: [], liftsRevision: repository.liftsRevision)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.setID, first.id)
        XCTAssertEqual(candidates.first?.rankingExerciseID, "bench")

        store.deleteSet(added)
        XCTAssertFalse(store.setLogs(for: exercise).contains { $0.id == added.id })
    }

    @MainActor
    func testPlannedWorkoutUsesImmutableExerciseSnapshot() {
        let repository = makePlannedRepository()
        let appState = AppState(repository: repository)
        guard let session = appState.workoutSessions.first,
              var prescription = appState.prescriptions(for: session).first else {
            return XCTFail("Expected seeded workout prescription")
        }

        XCTAssertTrue(appState.startWorkout(session))
        let originalName = appState.activeWorkout?.exercises.first?.exerciseName
        prescription.exerciseName = "Changed Plan Exercise"
        prescription.sets = 12
        repository.updateWorkoutPrescription(prescription)

        XCTAssertEqual(appState.activeWorkout?.exercises.first?.exerciseName, originalName)
        XCTAssertNotEqual(appState.activeWorkout?.exercises.first?.targetSets, 12)
    }

    @MainActor
    func testActiveWorkoutRejectsDuplicateExercisesAndClearsRemovedExerciseTimer() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench, bench])
        let exercise = try XCTUnwrap(appState.activeWorkout?.exercises.first)
        XCTAssertEqual(appState.activeWorkout?.exercises.count, 1)
        XCTAssertEqual(repository.workoutSetLogs.filter { $0.workoutID == appState.activeWorkout?.id }.count, bench.defaultSets)

        appState.updateActiveRestTimer(endsAt: .now.addingTimeInterval(120), exerciseID: exercise.id)
        appState.removeExerciseFromActiveWorkout(exercise)
        XCTAssertTrue(appState.activeWorkout?.exercises.isEmpty == true)
        XCTAssertNil(appState.activeWorkout?.restTimerEndsAt)
        XCTAssertNil(appState.activeWorkout?.restTimerExerciseID)
    }

    @MainActor
    func testFinishingAfterClockRollbackClampsCompletionToWorkoutStart() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])

        let start = Date(timeIntervalSince1970: 1_900_000_000)
        repository.activeWorkout?.startedAt = start
        var log = try XCTUnwrap(repository.workoutSetLogs.first(where: { $0.workoutID == appState.activeWorkout?.id }))
        log.weight = 225
        log.reps = 5
        log.isComplete = true
        repository.updateWorkoutSetLog(log)

        let completed = try XCTUnwrap(repository.finishActiveWorkout(effort: 3, notes: "", at: start.addingTimeInterval(-300)))
        XCTAssertEqual(completed.completedAt, start)
        XCTAssertEqual(completed.duration, 0)
    }

    @MainActor
    func testFinishingWorkoutTwiceCreatesOnlyOneHistoryEntry() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        _ = try XCTUnwrap(repository.startFreestyleWorkout(name: "Duplicate finish guard", gymID: nil, bodyweight: nil, unit: .pounds))
        repository.addExercisesToActiveWorkout([bench])
        var log = try XCTUnwrap(repository.workoutSetLogs.first(where: { $0.workoutID == repository.activeWorkout?.id }))
        log.weight = 225
        log.reps = 5
        log.isComplete = true
        repository.updateWorkoutSetLog(log)

        let firstFinish = try XCTUnwrap(repository.finishActiveWorkout(effort: 3, notes: ""))

        XCTAssertNil(repository.finishActiveWorkout(effort: 3, notes: ""))
        XCTAssertEqual(repository.completedWorkouts.filter { $0.id == firstFinish.id }.count, 1)
        XCTAssertNil(repository.activeWorkout)
    }

    @MainActor
    func testDeletingWorkoutHistoryRemovesUnfinishedPRQueueItems() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = makeCompletedWorkout(completedAt: .now)
        repository.completedWorkouts = [workout]
        let setID = workout.sets[0].id
        let candidate = WorkoutPRCandidate(
            completedWorkoutID: workout.id,
            setID: setID,
            exerciseSnapshotID: workout.exercises[0].id,
            rankingExerciseID: "bench",
            exerciseName: "Barbell Bench Press",
            weight: 225,
            repetitions: 5,
            unit: .pounds,
            previousBestKilograms: nil
        )
        repository.pendingWorkoutPRSubmissions = [
            PendingWorkoutPRSubmission(
                id: UUID(), candidate: candidate, localVideoURL: URL(fileURLWithPath: "/tmp/pending.mov"),
                state: .failed, attemptCount: 1, lastError: "Offline", submissionID: nil, updatedAt: .now
            ),
            PendingWorkoutPRSubmission(
                id: UUID(), candidate: candidate, localVideoURL: URL(fileURLWithPath: "/tmp/submitted.mov"),
                state: .submitted, attemptCount: 1, lastError: nil, submissionID: UUID(), updatedAt: .now
            )
        ]

        repository.deleteCompletedWorkout(workout)

        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertEqual(repository.pendingWorkoutPRSubmissions.map(\.state), [.submitted])

        let store = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: GatedWorkoutPRLiftSubmitter(),
            exercise: { id in MockData.exercises.first { $0.id == id } }
        )
        repository.workoutPreferences.automaticallySubmitVideoBackedPRs = true
        repository.currentProfile.id = UUID()
        XCTAssertTrue(store.pendingSubmissions.isEmpty)
        XCTAssertFalse(store.preferences.automaticallySubmitVideoBackedPRs)
    }

    @MainActor
    func testDeletingWorkoutHistoryInvalidatesHistoryChartsAndStrengthSummaries() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let completedAt = Date.now
        let workout = makeCompletedWorkout(completedAt: completedAt)
        repository.completedWorkouts = [workout]
        let store = TrainingProgressStore(repository: repository)
        let month = try XCTUnwrap(Calendar.current.dateInterval(of: .month, for: completedAt)?.start)

        XCTAssertEqual(store.workoutHistoryPresentation(
            displayedMonth: month,
            selectedDate: completedAt,
            referenceDate: completedAt
        ).selectedWorkouts.map(\.id), [workout.id])
        XCTAssertEqual(store.homeWeeklySummary(
            referenceDate: completedAt,
            currentWeek: nil,
            preferredUnit: .pounds
        ).completedWorkoutCount, 1)
        XCTAssertFalse(store.exerciseProgressPoints(for: "barbell_bench_press", preferredUnit: .pounds).isEmpty)
        XCTAssertTrue(store.strengthTierSummary.liftProgress.contains {
            $0.exerciseID == "bench" && $0.estimatedOneRepMaxKilograms != nil
        })

        var editedWorkout = workout
        editedWorkout.sets[0].weight = 245
        repository.updateCompletedWorkout(editedWorkout)

        XCTAssertEqual(store.homeWeeklySummary(
            referenceDate: completedAt,
            currentWeek: nil,
            preferredUnit: .pounds
        ).volume, 1_225, accuracy: 0.001)
        XCTAssertEqual(
            store.exerciseProgressPoints(for: "barbell_bench_press", preferredUnit: .pounds).first?.weight,
            245
        )
        XCTAssertEqual(
            try XCTUnwrap(store.strengthTierSummary.liftProgress.first { $0.exerciseID == "bench" }?.estimatedOneRepMaxKilograms),
            RankingCalculator.epleyOneRepMax(weight: RankingCalculator.poundsToKilograms(245), repetitions: 5),
            accuracy: 0.001
        )

        repository.deleteCompletedWorkout(editedWorkout)

        XCTAssertTrue(store.workoutHistoryPresentation(
            displayedMonth: month,
            selectedDate: completedAt,
            referenceDate: completedAt
        ).selectedWorkouts.isEmpty)
        XCTAssertEqual(store.homeWeeklySummary(
            referenceDate: completedAt,
            currentWeek: nil,
            preferredUnit: .pounds
        ).completedWorkoutCount, 0)
        XCTAssertTrue(store.exerciseProgressPoints(for: "barbell_bench_press", preferredUnit: .pounds).isEmpty)
        XCTAssertFalse(store.strengthTierSummary.liftProgress.contains {
            $0.exerciseID == "bench" && $0.estimatedOneRepMaxKilograms != nil
        })
    }

    @MainActor
    func testPastCalendarWorkoutIsSavedOnSelectedDateWithRealElapsedDuration() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let calendar = Calendar.current
        let startedAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 45)))
        let targetDate = calendar.startOfDay(for: try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: startedAt)))
        let workout = try XCTUnwrap(repository.startFreestyleWorkout(
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            historyDate: targetDate,
            at: startedAt
        ))
        let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        repository.addExercisesToActiveWorkout([exercise])
        var set = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id })
        set.weight = 185
        set.reps = 5
        set.isComplete = true
        set.performedAt = startedAt
        repository.updateWorkoutSetLog(set)

        let completedAt = startedAt.addingTimeInterval(1_800)
        let completed = try XCTUnwrap(repository.finishActiveWorkout(effort: 3, notes: "", at: completedAt))

        XCTAssertTrue(calendar.isDate(completed.startedAt, inSameDayAs: targetDate))
        XCTAssertTrue(calendar.isDate(completed.completedAt, inSameDayAs: targetDate))
        XCTAssertEqual(completed.duration, 1_800, accuracy: 1)
        let recordedSet = try XCTUnwrap(completed.sets.first { $0.id == set.id })
        XCTAssertTrue(calendar.isDate(recordedSet.performedAt, inSameDayAs: targetDate))
        XCTAssertEqual(recordedSet.performedAt, completed.startedAt)
        XCTAssertEqual(completed.dayLabel, targetDate.formatted(.dateTime.weekday(.wide)))
    }

    @MainActor
    func testPastCalendarPlannedWorkoutKeepsItsPlanSessionAndDate() throws {
        let appState = makePlannedAppState()
        let repository = appState.repository
        let session = try XCTUnwrap(repository.workoutSessions.first)
        let targetDate = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: -7, to: .now)!)

        XCTAssertTrue(appState.startWorkout(session, historyDate: targetDate))
        let workout = try XCTUnwrap(appState.activeWorkout)
        XCTAssertEqual(workout.sourceSessionID, session.id)
        XCTAssertFalse(workout.exercises.isEmpty)
        var set = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id })
        set.weight = 135
        set.reps = 5
        set.isComplete = true
        repository.updateWorkoutSetLog(set)

        let completed = try XCTUnwrap(appState.finishActiveWorkout(effort: 3, notes: ""))

        XCTAssertEqual(completed.sourceSessionID, session.id)
        XCTAssertTrue(Calendar.current.isDate(completed.completedAt, inSameDayAs: targetDate))
        XCTAssertFalse(completed.exercises.isEmpty)
    }

    @MainActor
    func testActiveWorkoutStoreClearsDraftForANewAccount() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ActiveWorkoutStore(repository: repository)
        let workout = repository.startFreestyleWorkout(
            name: "Private workout",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            at: .now
        )
        let workoutID = try! XCTUnwrap(workout?.id)
        _ = repository.addWorkoutSetLog(
            prescriptionID: UUID(),
            workoutID: workoutID,
            unit: .pounds
        )
        XCTAssertNotNil(store.workout)

        repository.currentProfile.id = UUID()

        XCTAssertNil(store.workout)
        XCTAssertFalse(repository.workoutSetLogs.contains { $0.workoutID == workoutID })
    }

    @MainActor
    func testActiveWorkoutStoreCanReadANewAccountDraftAfterScopeSynchronization() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ActiveWorkoutStore(repository: repository)
        repository.currentProfile.id = UUID()
        store.synchronizeAccountScope()

        let workout = try XCTUnwrap(repository.startFreestyleWorkout(
            name: "New account workout",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            at: .now
        ))

        XCTAssertEqual(store.workout?.id, workout.id)
    }

    @MainActor
    func testUpdatingCompletedWorkoutReplacesAndPersistsHistoryEntry() async throws {
        let store = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: store)
        let original = makeCompletedWorkout(completedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let later = makeCompletedWorkout(completedAt: Date(timeIntervalSince1970: 1_800_086_400))
        repository.completedWorkouts = [original, later]
        repository.deletedCompletedWorkoutIDs.insert(original.id)

        var edited = original
        edited.completedAt = Date(timeIntervalSince1970: 1_800_172_800)
        edited.notes = "Adjusted after workout"
        edited.effort = 5
        edited.sets[0].weight = 235
        edited.sets[0].reps = 4

        repository.updateCompletedWorkout(edited)

        XCTAssertEqual(repository.completedWorkouts.map(\.id), [edited.id, later.id])
        let saved = try XCTUnwrap(repository.completedWorkouts.first)
        XCTAssertEqual(saved.notes, "Adjusted after workout")
        XCTAssertEqual(saved.effort, 5)
        XCTAssertEqual(saved.sets[0].weight, 235)
        XCTAssertEqual(saved.sets[0].reps, 4)
        XCTAssertFalse(repository.deletedCompletedWorkoutIDs.contains(original.id))

        try await Task.sleep(for: .milliseconds(1_200))
        let persisted = try XCTUnwrap(store.loadSnapshot()?.completedWorkouts.first(where: { $0.id == edited.id }))
        XCTAssertEqual(persisted.notes, "Adjusted after workout")
        XCTAssertEqual(persisted.sets[0].weight, 235)
    }

    @MainActor
    func testWorkoutSyncRemovesSuccessfulDeletionRetriesAndRetainsFailures() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = WorkoutSyncServiceStub()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workoutID = UUID()
        repository.deletedCompletedWorkoutIDs = [workoutID]

        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(service.deletedIDs, [workoutID])
        XCTAssertTrue(repository.deletedCompletedWorkoutIDs.isEmpty)

        service.shouldFailDeletion = true
        repository.deletedCompletedWorkoutIDs = [workoutID]
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(service.deletedIDs, [workoutID, workoutID])
        XCTAssertEqual(repository.deletedCompletedWorkoutIDs, [workoutID])
    }

    @MainActor
    func testWorkoutSyncRemovesEntirePreviousAccountPlanGraph() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let plan = WorkoutPlan(id: UUID(), name: "Previous Account Plan", createdAt: .now)
        repository.addWorkoutPlan(plan)
        let planWeekIDs = Set(repository.workoutWeeks.filter { $0.planID == plan.id }.map(\.id))
        let planSessionIDs = Set(repository.workoutSessions.filter { planWeekIDs.contains($0.weekID) }.map(\.id))
        XCTAssertFalse(planWeekIDs.isEmpty)
        XCTAssertFalse(planSessionIDs.isEmpty)
        let store = WorkoutSyncStore(repository: repository, service: WorkoutSyncServiceStub())

        repository.currentProfile.id = UUID()
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
        XCTAssertFalse(repository.workoutWeeks.contains { $0.planID == plan.id })
        XCTAssertFalse(repository.workoutSessions.contains { planWeekIDs.contains($0.weekID) })
        XCTAssertFalse(repository.workoutPrescriptions.contains { planSessionIDs.contains($0.sessionID) })
    }

    @MainActor
    func testWorkoutSyncRebuildsAchievementUnlocksAfterAccountHistoryRestore() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = WorkoutSyncServiceStub()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let restoredUserID = UUID()
        let workout = makeCompletedWorkout(completedAt: Date(timeIntervalSince1970: 1_800_000_000))
        service.completedWorkoutSnapshots = [CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: restoredUserID,
            payload: try JSONEncoder().encode(workout),
            completedAt: workout.completedAt
        )]

        repository.currentProfile.id = restoredUserID
        repository.achievementUnlocks = []
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(repository.completedWorkouts.map(\.id), [workout.id])
        XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "First Workout" })
    }

    func testCommunityContentPolicyAllowsOrdinaryTrainingText() {
        XCTAssertTrue(CommunityContentPolicy.allows("Strong Session", "Hit a clean personal best today."))
    }

    func testCommunityContentPolicyRejectsObfuscatedProhibitedText() {
        XCTAssertFalse(CommunityContentPolicy.allows("That was sh1t"))
    }

    @MainActor
    func testNotificationReadStateSynchronizesWithRemoteService() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = RecordingNotificationService()
        let store = NotificationStore(
            repository: repository,
            notificationService: service,
            deviceID: "notification-test-device"
        )
        let firstID = UUID()
        let secondID = UUID()
        repository.notifications = [
            NotificationItem(id: firstID, title: "First", message: "", kind: "Test", createdAt: .now, isRead: false),
            NotificationItem(id: secondID, title: "Second", message: "", kind: "Test", createdAt: .now, isRead: false)
        ]

        await store.markRead(firstID, generation: store.readyGeneration)
        let revisionBeforeMarkAll = repository.notificationsRevision
        await store.markAllRead(generation: store.readyGeneration)

        XCTAssertEqual(repository.notificationsRevision, revisionBeforeMarkAll + 1)
        XCTAssertEqual(service.markedIDs, [firstID, secondID])
        XCTAssertTrue(repository.notifications.allSatisfy(\.isRead))
    }

    @MainActor
    func testNotificationReadFailureKeepsUnacknowledgedRowsUnreadForRetry() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = RecordingNotificationService()
        let store = NotificationStore(repository: repository, notificationService: service)
        let items = (1...3).map { index in
            NotificationItem(id: UUID(), title: "Message \(index)", message: "", kind: "Test", createdAt: .now, isRead: false)
        }
        store.replaceNotifications(items)
        service.failedMarkID = items[1].id
        await store.markAllRead(generation: store.readyGeneration)
        XCTAssertEqual(store.notifications.map(\.isRead), [true, false, false])
        XCTAssertEqual(service.markedIDs, Array(items.prefix(2)).map(\.id))
        XCTAssertNotNil(store.markReadError)

        service.failedMarkID = nil
        await store.markAllRead(generation: store.readyGeneration)
        XCTAssertTrue(store.notifications.allSatisfy(\.isRead))
        XCTAssertEqual(Array(service.markedIDs.suffix(2)), Array(items.suffix(2)).map(\.id))
        XCTAssertNil(store.markReadError)
    }

    @MainActor
    func testNotificationRefreshPreservesCachedItemsWhenRemoteFetchFails() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = RecordingNotificationService()
        let store = NotificationStore(repository: repository, notificationService: service)
        let notification = NotificationItem(
            id: UUID(), title: "Cached", message: "", kind: "Test", createdAt: .now, isRead: false
        )
        repository.notifications = [notification]
        service.shouldFailRefresh = true

        await store.refreshProductionData()

        XCTAssertEqual(repository.notifications, [notification])
        XCTAssertTrue(store.hasLoaded)
        XCTAssertNotNil(store.refreshError)

        repository.currentProfile.id = UUID()
        service.shouldFailRefresh = false
        await store.refreshProductionData()

        XCTAssertTrue(repository.notifications.isEmpty)
        XCTAssertNil(store.refreshError)
    }

    @MainActor
    func testNotificationRefreshFailureCanBeRetriedSuccessfully() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = RecordingNotificationService()
        let store = NotificationStore(repository: repository, notificationService: service)
        service.shouldFailRefresh = true

        await store.refreshProductionData()

        XCTAssertTrue(repository.notifications.isEmpty)
        XCTAssertNotNil(store.refreshError)
        XCTAssertTrue(store.hasLoaded)

        let notification = NotificationItem(
            id: UUID(), title: "New", message: "A ranking changed", kind: "Ranking", createdAt: .now, isRead: false
        )
        service.shouldFailRefresh = false
        service.response = [notification]
        await store.refreshProductionData()

        XCTAssertNil(store.refreshError)
        XCTAssertEqual(repository.notifications, [notification])
    }

    @MainActor
    func testSuccessfulEmptyNotificationRefreshIsNotAnError() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = NotificationStore(repository: repository, notificationService: RecordingNotificationService())

        await store.refreshProductionData()

        XCTAssertTrue(repository.notifications.isEmpty)
        XCTAssertTrue(store.hasLoaded)
        XCTAssertNil(store.refreshError)
    }

    @MainActor
    func testWarmupOnlyWorkoutCannotFinishOrChangeStreak() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        let appState = AppState(repository: repository)
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        let bench = try! XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        appState.addExercisesToActiveWorkout([bench])
        var log = try! XCTUnwrap(repository.workoutSetLogs.first(where: { $0.workoutID == appState.activeWorkout?.id }))
        log.weight = 135
        log.reps = 10
        log.isWarmup = true
        log.isComplete = true
        appState.updateSetLog(log)

        XCTAssertNil(appState.finishActiveWorkout(effort: 2, notes: "Warmup only"))
        XCTAssertNotNil(appState.activeWorkout)
        XCTAssertEqual(appState.workoutStreak(), 0)
    }

    @MainActor
    func testFinishedWorkoutsOnOneDayDoNotQualifyForAWeeklyStreak() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        let appState = AppState(repository: repository)
        let bench = try! XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))

        for weight in [225.0, 235.0] {
            XCTAssertTrue(appState.startFreestyleWorkoutInstance())
            appState.addExercisesToActiveWorkout([bench])
            var log = try! XCTUnwrap(repository.workoutSetLogs.first(where: { $0.workoutID == appState.activeWorkout?.id }))
            log.weight = weight
            log.reps = 5
            log.isComplete = true
            appState.updateSetLog(log)
            XCTAssertNotNil(appState.finishActiveWorkout(effort: 3, notes: ""))
        }

        XCTAssertEqual(appState.completedWorkouts.count, 2)
        XCTAssertNotEqual(appState.completedWorkouts[0].id, appState.completedWorkouts[1].id)
        XCTAssertEqual(appState.workoutStreak(), 0)
    }

    @MainActor
    func testPRDetectionUsesExactRepsUnitsAndCanonicalMappings() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.completedWorkouts = []
        let appState = AppState(repository: repository)
        let bench = try! XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }))
        let sumo = try! XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "sumo_deadlift" }))
        let machine = try! XCTUnwrap(appState.trainingExerciseLibrary.first(where: { $0.id == "machine_chest_press" }))

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench, sumo, machine])
        guard let active = appState.activeWorkout else { return XCTFail("Expected active workout") }
        for exercise in active.exercises {
            guard var log = repository.workoutSetLogs.first(where: {
                $0.workoutID == active.id && $0.prescriptionID == exercise.id
            }) else { continue }
            log.weight = exercise.exerciseID == "machine_chest_press" ? 5_000 : 500
            log.reps = exercise.exerciseID == "sumo_deadlift" ? 3 : 5
            log.recordedUnit = .kilograms
            log.isComplete = true
            appState.updateSetLog(log)
        }

        let candidates = appState.activeWorkoutPRCandidates()
        XCTAssertTrue(candidates.contains { $0.rankingExerciseID == "bench" && $0.repetitions == 5 })
        XCTAssertTrue(candidates.contains { $0.rankingExerciseID == "deadlift" && $0.repetitions == 3 })
        XCTAssertFalse(candidates.contains { $0.exerciseName == machine.name })
        XCTAssertEqual(candidates.first(where: { $0.rankingExerciseID == "bench" })?.normalizedKilograms ?? 0, 500, accuracy: 0.001)
    }

    func testWebSetPrivacySurvivesNotesEditAndPrivateSetsCannotBecomeSharedPRs() throws {
        var workout = makeCompletedWorkout(completedAt: .now)
        var privateSet = workout.sets[0]
        privateSet.id = UUID()
        privateSet.weight = 315
        privateSet.isPrivate = true
        workout.sets[0].isPrivate = false
        var legacy = workout.sets[0]
        legacy.id = UUID()
        legacy.isPrivate = nil
        legacy.weight = 100
        workout.sets += [privateSet, legacy]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var edited = try decoder.decode(CompletedWorkout.self, from: encoder.encode(workout))
        edited.notes = "Unrelated edit"
        let data = try encoder.encode(edited)
        let saved = try decoder.decode(CompletedWorkout.self, from: data)
        XCTAssertEqual(saved.sets, workout.sets)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sets = try XCTUnwrap(json["sets"] as? [[String: Any]])
        XCTAssertEqual(sets[0]["isPrivate"] as? Bool, false)
        XCTAssertEqual(sets[1]["isPrivate"] as? Bool, true)
        XCTAssertNil(sets[2]["isPrivate"])
        var invalid = sets[1]
        invalid["isPrivate"] = "false"
        XCTAssertThrowsError(try decoder.decode(WorkoutSetLog.self, from: JSONSerialization.data(withJSONObject: invalid)))
        let candidates = WorkoutPRDetector.candidates(
            workoutID: saved.id, exercises: saved.exercises, sets: saved.sets,
            existingLifts: [], completedWorkouts: [], excludingCompletedWorkoutID: saved.id
        )
        XCTAssertEqual(candidates.map(\.setID), [workout.sets[0].id])
    }

    func testWorkoutPRDetectorChoosesBestSetAndExcludesCurrentWorkoutFromHistory() throws {
        var historical = makeCompletedWorkout(completedAt: .now.addingTimeInterval(-86_400))
        historical.sets[0].weight = 240

        var current = makeCompletedWorkout(completedAt: .now)
        current.sets[0].weight = 235
        var best = current.sets[0]
        best.id = UUID()
        best.setNumber = 2
        best.weight = 245
        current.sets.append(best)

        let candidates = WorkoutPRDetector.candidates(
            workoutID: current.id,
            exercises: current.exercises,
            sets: current.sets,
            existingLifts: [],
            completedWorkouts: [historical, current],
            excludingCompletedWorkoutID: current.id
        )

        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidate.setID, best.id)
        XCTAssertEqual(candidate.weight, 245)
        XCTAssertEqual(
            candidate.previousBestKilograms ?? 0,
            RankingCalculator.poundsToKilograms(240),
            accuracy: 0.001
        )

        let blockingLift = makeLift(
            userID: UUID(),
            weight: 250,
            exerciseID: "bench",
            repetitions: 5
        )
        XCTAssertTrue(
            WorkoutPRDetector.candidates(
                workoutID: current.id,
                exercises: current.exercises,
                sets: current.sets,
                existingLifts: [blockingLift],
                completedWorkouts: [historical, current],
                excludingCompletedWorkoutID: current.id
            ).isEmpty
        )
    }

    func testHeavierHigherRepHistoryPreventsWeakerLowerRepRecord() {
        var historical = makeCompletedWorkout(completedAt: .now.addingTimeInterval(-86_400))
        historical.sets[0].weight = 203.93
        historical.sets[0].reps = 8
        var current = makeCompletedWorkout(completedAt: .now)
        current.sets[0].weight = 135
        current.sets[0].reps = 5
        func candidates() -> [WorkoutPRCandidate] {
            WorkoutPRDetector.candidates(workoutID: current.id, exercises: current.exercises,
                sets: current.sets, existingLifts: [], completedWorkouts: [historical], excludingCompletedWorkoutID: nil)
        }
        XCTAssertTrue(candidates().isEmpty)
        current.sets[0].weight = 205
        XCTAssertEqual(candidates().count, 1)
        historical.sets[0].weight = RankingCalculator.poundsToKilograms(210)
        historical.sets[0].recordedUnit = .kilograms
        XCTAssertTrue(candidates().isEmpty)
        historical.sets[0].reps = 3
        XCTAssertEqual(candidates().count, 1, "Fewer reps do not establish a five-rep record")
    }

    @MainActor
    func testFinalSetCancelsRestAndReviewPauseIsExcludedFromSavedDuration() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        let workout = try XCTUnwrap(repository.activeWorkout)
        let exercise = try XCTUnwrap(workout.exercises.first)
        var clock = workout.startedAt.addingTimeInterval(60)
        let notifications = TestWorkoutRestNotificationScheduler()
        let store = ActiveWorkoutStore(repository: repository, now: { clock }, restNotificationScheduler: notifications)
        let logs = store.setLogs(for: exercise)
        store.updateRestTimer(endsAt: clock.addingTimeInterval(180), exerciseID: exercise.id)
        for (index, var log) in logs.enumerated() {
            log.weight = 135
            log.reps = 5
            XCTAssertEqual(store.applySetCompletion(log, isComplete: true, source: .manual), index < logs.count - 1)
        }
        XCTAssertNil(store.workout?.restTimerEndsAt)
        XCTAssertEqual(notifications.cancelCount, 1)
        store.pause()
        clock = clock.addingTimeInterval(120)
        let saved = try XCTUnwrap(store.finish(effort: 3, notes: "Reviewed"))
        XCTAssertEqual(saved.duration, 60, accuracy: 0.01)
        XCTAssertEqual(saved.effort, 3)
        XCTAssertEqual(saved.notes, "Reviewed")
    }

    @MainActor
    func testWorkoutPRSubmissionStoreOwnsMediaQueueSubmissionAndWorkoutLinking() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let gymID = repository.currentProfile.primaryGymID
        repository.gyms = [Gym(id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)]
        repository.joinedGymIDs = [gymID]
        let competitionStore = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository),
            mediaUploadService: MockMediaUploadService(),
            analyticsService: MockAnalyticsService()
        )
        let videoURL = URL(fileURLWithPath: "/tmp/workout-pr-test.mov")
        let videoStore = TestWorkoutVideoStore(url: videoURL)
        let flakySubmitter = FlakyWorkoutPRLiftSubmitter(
            delegate: competitionStore,
            remainingFailures: 1
        )
        let pendingID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let store = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: flakySubmitter,
            videoStore: videoStore,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            now: { timestamp },
            makeID: { pendingID }
        )
        let workout = makeExerciseHistoryWorkout(
            completedAt: timestamp,
            unit: .pounds,
            sets: [(weight: 315, reps: 1, warmup: false, complete: true)]
        )
        repository.completedWorkouts = [workout]
        store.setAutomaticSubmissionEnabled(true)

        let data = Data([0x01, 0x02, 0x03])
        let persistedVideoURL = try await store.persistVideo(data, fileExtension: "mp4")
        XCTAssertEqual(persistedVideoURL, videoURL)
        XCTAssertEqual(videoStore.savedData, data)
        XCTAssertEqual(videoStore.savedExtension, "mp4")

        let candidate = try XCTUnwrap(store.candidates(for: workout, existingLifts: []).first)
        let initialLiftCount = repository.lifts.count
        await store.submitVideoBackedPRs(
            for: workout,
            videoURLsBySetID: [candidate.setID: videoURL],
            existingLifts: []
        )

        var pending = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(pending.id, pendingID)
        XCTAssertEqual(pending.state, .failed)
        XCTAssertEqual(pending.attemptCount, 1)
        XCTAssertEqual(repository.lifts.count, initialLiftCount)

        await store.retryFailedSubmissions()
        pending = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(pending.state, .submitted)
        XCTAssertEqual(pending.attemptCount, 2)
        XCTAssertEqual(flakySubmitter.attemptCount, 2)
        XCTAssertEqual(flakySubmitter.submissionIDs, [pendingID, pendingID])
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
        XCTAssertEqual(repository.lifts.first(where: { $0.id == pendingID })?.id, pendingID)
        XCTAssertEqual(videoStore.removedURLs, [videoURL])
        XCTAssertEqual(repository.completedWorkouts.first?.linkedSubmissionIDs, [pending.submissionID].compactMap { $0 })

        await store.submitVideoBackedPRs(
            for: workout,
            videoURLsBySetID: [candidate.setID: videoURL],
            existingLifts: []
        )
        XCTAssertEqual(store.pendingSubmissions.first?.attemptCount, 2)
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
    }

    @MainActor
    func testWorkoutPRVideoRetryKeepsFailedEvidenceAndReusesSubmission() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let gymID = repository.currentProfile.primaryGymID
        repository.gyms = [Gym(id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)]
        repository.joinedGymIDs = [gymID]
        let mediaService = SequencedWorkoutPRMediaUploadService(remainingFailures: 2)
        let competitionStore = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository),
            mediaUploadService: mediaService,
            analyticsService: MockAnalyticsService()
        )
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let videoURL = URL(fileURLWithPath: "/tmp/workout-pr-retry.mov")
        let videoStore = TestWorkoutVideoStore(url: videoURL)
        let store = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: competitionStore,
            videoStore: videoStore,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            now: { timestamp }
        )
        let workout = makeExerciseHistoryWorkout(
            completedAt: timestamp,
            unit: .pounds,
            sets: [(weight: 315, reps: 1, warmup: false, complete: true)]
        )
        repository.completedWorkouts = [workout]
        store.setAutomaticSubmissionEnabled(true)

        let videoData = Data([0x01, 0x02, 0x03])
        let persistedVideoURL = try await store.persistVideo(videoData, fileExtension: "mov")
        XCTAssertEqual(persistedVideoURL, videoURL)
        let candidate = try XCTUnwrap(store.candidates(for: workout, existingLifts: []).first)
        let initialLiftCount = repository.lifts.count

        await store.submitVideoBackedPRs(
            for: workout,
            videoURLsBySetID: [candidate.setID: videoURL],
            existingLifts: []
        )

        var pending = try XCTUnwrap(store.pendingSubmissions.first)
        let originalSubmissionID = try XCTUnwrap(pending.submissionID)
        XCTAssertEqual(pending.state, .failed)
        XCTAssertEqual(pending.attemptCount, 1)
        XCTAssertEqual(pending.localVideoURL, videoURL)
        XCTAssertTrue(videoStore.removedURLs.isEmpty)
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
        XCTAssertEqual(mediaService.uploadLiftIDs, [originalSubmissionID])

        await store.retryFailedSubmissions()

        pending = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(pending.state, .failed)
        XCTAssertEqual(pending.submissionID, originalSubmissionID)
        XCTAssertEqual(pending.attemptCount, 2)
        XCTAssertEqual(pending.localVideoURL, videoURL)
        XCTAssertTrue(videoStore.removedURLs.isEmpty)
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
        XCTAssertEqual(mediaService.uploadLiftIDs, [originalSubmissionID, originalSubmissionID])

        await store.retryFailedSubmissions()

        pending = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(pending.state, .submitted)
        XCTAssertEqual(pending.submissionID, originalSubmissionID)
        XCTAssertEqual(pending.attemptCount, 3)
        XCTAssertNil(pending.localVideoURL)
        XCTAssertEqual(videoStore.removedURLs, [videoURL])
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
        XCTAssertEqual(mediaService.uploadLiftIDs, [originalSubmissionID, originalSubmissionID, originalSubmissionID])
        let lift = try XCTUnwrap(repository.lifts.first { $0.id == originalSubmissionID })
        XCTAssertNotNil(lift.videoAssetID)
        XCTAssertEqual(lift.evidenceStatus, .videoBacked)
        XCTAssertEqual(repository.completedWorkouts.first?.linkedSubmissionIDs, [originalSubmissionID])

        pending.state = .failed
        repository.upsertPendingPRSubmission(pending)
        await store.retryFailedSubmissions()
        pending = try XCTUnwrap(store.pendingSubmissions.first)
        XCTAssertEqual(pending.state, .failed)
        XCTAssertEqual(pending.submissionID, originalSubmissionID)
        XCTAssertNil(pending.localVideoURL)
        XCTAssertNotNil(pending.lastError)
        XCTAssertEqual(repository.lifts.count, initialLiftCount + 1)
        XCTAssertEqual(mediaService.uploadLiftIDs.count, 3)
    }

    @MainActor
    func testWorkoutPRSubmissionStorePublishesSelfReportedPRWithoutVideoWhenEnabled() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let gymID = repository.currentProfile.primaryGymID
        repository.gyms = [Gym(id: gymID, name: "Downtown Strength", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)]
        repository.joinedGymIDs = [gymID]
        let competitionStore = CompetitionStore(
            repository: repository,
            liftService: MockLiftService(repository: repository),
            mediaUploadService: MockMediaUploadService(),
            analyticsService: MockAnalyticsService()
        )
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let store = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: competitionStore,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            now: { timestamp }
        )
        let workout = makeExerciseHistoryWorkout(
            completedAt: timestamp,
            unit: .pounds,
            sets: [(weight: 315, reps: 1, warmup: false, complete: true)]
        )
        repository.completedWorkouts = [workout]
        store.setAutomaticSubmissionEnabled(true)

        let candidate = try XCTUnwrap(store.candidates(for: workout, existingLifts: []).first)
        await store.submitVideoBackedPRs(for: workout, videoURLsBySetID: [:], existingLifts: [])

        let submission = try XCTUnwrap(repository.lifts.last)
        XCTAssertNotNil(submission.competitiveMovement)
        XCTAssertEqual(submission.repetitions, candidate.repetitions)
        XCTAssertEqual(submission.resolvedEvidenceStatus, .selfReported)
        XCTAssertEqual(submission.verificationStatus, .selfReported)
        XCTAssertLessThanOrEqual(submission.leaderboardEligibleAt, timestamp)
        XCTAssertEqual(repository.completedWorkouts.first?.linkedSubmissionIDs, [submission.id])
    }

    @MainActor
    func testWorkoutPRSubmissionStorePrunesExpiredRetryMedia() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let videoURL = URL(fileURLWithPath: "/tmp/expired-workout-pr.mov")
        let videoStore = TestWorkoutVideoStore(url: videoURL)
        let workout = makeExerciseHistoryWorkout(
            completedAt: now,
            unit: .pounds,
            sets: [(weight: 315, reps: 1, warmup: false, complete: true)]
        )
        let set = try XCTUnwrap(workout.sets.first)
        let exercise = try XCTUnwrap(workout.exercises.first)
        repository.pendingWorkoutPRSubmissions = [PendingWorkoutPRSubmission(
            id: UUID(),
            candidate: WorkoutPRCandidate(
                completedWorkoutID: workout.id,
                setID: set.id,
                exerciseSnapshotID: exercise.id,
                rankingExerciseID: "bench",
                exerciseName: exercise.exerciseName,
                weight: set.weight ?? 0,
                repetitions: set.reps ?? 1,
                unit: workout.unit,
                previousBestKilograms: nil
            ),
            localVideoURL: videoURL,
            state: .failed,
            attemptCount: 1,
            lastError: "Offline",
            submissionID: nil,
            updatedAt: now.addingTimeInterval(-31 * 24 * 60 * 60)
        )]

        _ = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: GatedWorkoutPRLiftSubmitter(),
            videoStore: videoStore,
            exercise: { id in MockData.exercises.first { $0.id == id } },
            now: { now }
        )

        XCTAssertTrue(repository.pendingWorkoutPRSubmissions.isEmpty)
        XCTAssertEqual(videoStore.removedURLs, [videoURL])
    }

    @MainActor
    func testWorkoutPRSubmissionStoreDoesNotDuplicateAnInFlightSubmission() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let submitter = GatedWorkoutPRLiftSubmitter()
        let store = WorkoutPRSubmissionStore(
            repository: repository,
            liftSubmitter: submitter,
            exercise: { id in MockData.exercises.first { $0.id == id } }
        )
        let workout = makeExerciseHistoryWorkout(
            completedAt: .now,
            unit: .pounds,
            sets: [(weight: 315, reps: 1, warmup: false, complete: true)]
        )
        repository.completedWorkouts = [workout]
        store.setAutomaticSubmissionEnabled(true)
        let candidate = try XCTUnwrap(store.candidates(for: workout, existingLifts: []).first)
        let videoURL = URL(fileURLWithPath: "/tmp/workout-pr-in-flight.mov")

        let firstSubmission = Task {
            await store.submitVideoBackedPRs(
                for: workout,
                videoURLsBySetID: [candidate.setID: videoURL],
                existingLifts: []
            )
        }
        for _ in 0..<20 where submitter.attemptCount == 0 {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        await store.submitVideoBackedPRs(
            for: workout,
            videoURLsBySetID: [candidate.setID: videoURL],
            existingLifts: []
        )
        XCTAssertEqual(submitter.attemptCount, 1)
        repository.currentProfile.id = UUID()
        submitter.releaseSubmission()
        await firstSubmission.value
        XCTAssertTrue(repository.pendingWorkoutPRSubmissions.isEmpty)
    }

    @MainActor
    func testPauseDurationAndMidnightDoNotDependOnCalendarDay() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        guard var active = repository.activeWorkout else { return XCTFail("Expected active workout") }
        let end = Date(timeIntervalSince1970: 1_800_100_000)
        active.startedAt = end.addingTimeInterval(-7_200)
        active.accumulatedPausedTime = 1_800
        repository.activeWorkout = active

        XCTAssertEqual(repository.activeWorkout?.elapsedDuration(at: end) ?? 0, 5_400, accuracy: 0.001)
    }

    @MainActor
    func testResetClearsActiveAndHistoryAndRestoresCatalogData() {
        let store = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: store)
        let appState = AppState(repository: repository)
        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        repository.completedWorkouts.append(
            CompletedWorkout(
                id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
                name: "Temporary", dayLabel: "Monday", startedAt: .now, completedAt: .now,
                duration: 60, effort: 3, notes: "", gymID: nil, bodyweight: nil,
                unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
            )
        )

        repository.reset()

        XCTAssertNil(repository.activeWorkout)
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertTrue(repository.workoutPlans.isEmpty)
        XCTAssertFalse(MockData.trainingExerciseLibrary.isEmpty)
        XCTAssertNotNil(store.loadSnapshot())
    }

    @MainActor

    func testBundledProgramsAreCompleteAndReferenceCatalogExercises() {
        let templates = WorkoutProgramCatalog.templates
        let catalogIDs = Set(MockData.trainingExerciseLibrary.map(\.id))

        XCTAssertEqual(templates.count, 20)
        for template in templates {
            XCTAssertEqual(template.sessions.count, template.daysPerWeek, template.name)
            XCTAssertFalse(template.sessions.flatMap(\.exercises).isEmpty, template.name)
            XCTAssertTrue(
                template.sessions.flatMap(\.exercises).allSatisfy { catalogIDs.contains($0.exerciseID) },
                "\(template.name) references an exercise missing from the bundled catalog."
            )
        }
    }

    func testBundledProgramsMatchTheirTrainingIntent() throws {
        let templates = WorkoutProgramCatalog.templates
        let powerlifting = templates.filter { $0.category == .powerlifting }
        XCTAssertEqual(powerlifting.count, 3)
        for template in powerlifting {
            XCTAssertTrue(template.name.localizedCaseInsensitiveContains("powerlifting"), template.name)
            let exerciseIDs = Set(template.sessions.flatMap(\.exercises).map(\.exerciseID))
            XCTAssertTrue(["back_squat", "barbell_bench_press", "conventional_deadlift"].allSatisfy(exerciseIDs.contains), template.name)
            XCTAssertTrue([.fixed, .percentage].contains(template.defaultProgression), template.name)
        }

        let intermediatePowerlifting = try XCTUnwrap(powerlifting.first { $0.id == "intermediate_powerlifting_12" })
        XCTAssertEqual(intermediatePowerlifting.defaultProgression, .percentage)
        XCTAssertEqual(Set(intermediatePowerlifting.requiredTrainingMaxExerciseIDs), Set(["back_squat", "barbell_bench_press", "conventional_deadlift"]))

        for template in templates where template.category == .bodybuilding {
            XCTAssertTrue(template.name.localizedCaseInsensitiveContains("bodybuilding") || template.name == "Adaptive Hypertrophy", template.name)
            XCTAssertTrue([.rirRepRange, .fixed, .adaptive].contains(template.defaultProgression), template.name)
        }
    }

    @MainActor
    func testAdaptiveProgramsSupportEveryScheduleAndRestoreTheirVariants() throws {
        let catalogIDs = Set(MockData.trainingExerciseLibrary.map(\.id))
        for strength in [true, false] {
            let family = try XCTUnwrap(WorkoutProgramCatalog.template(id: "adaptive_\(strength ? "strength" : "hypertrophy")_3d_12"))
            let variants = WorkoutProgramCatalog.scheduleVariants(for: family)
            XCTAssertEqual(variants.map(\.daysPerWeek), [2, 3, 4, 5, 6])
            for template in variants {
                XCTAssertEqual(WorkoutProgramCatalog.template(id: template.id), template)
                XCTAssertEqual(template.sessions.count, template.daysPerWeek)
                XCTAssertEqual(Set(template.sessions.map(\.dayIndex)).count, template.daysPerWeek)
                XCTAssertTrue(template.sessions.flatMap(\.exercises).allSatisfy { catalogIDs.contains($0.exerciseID) })
                let repository = DemoRepository()
                let plan = repository.startWorkoutProgram(
                    template: template, startDate: .now, scheduledWeekdays: template.sessions.map(\.dayIndex),
                    method: .adaptive, preferredUnit: .kilograms, trainingMaxKilograms: [:]
                )
                let weekIDs = Set(repository.workoutWeeks.filter { $0.planID == plan.id }.map(\.id))
                XCTAssertEqual(repository.workoutSessions.filter { weekIDs.contains($0.weekID) }.count, template.daysPerWeek * 12)
                let settings = try XCTUnwrap(repository.workoutPlanProgressionSettings.first { $0.planID == plan.id })
                let restored = try JSONDecoder().decode(WorkoutPlanProgressionSettings.self, from: JSONEncoder().encode(settings))
                XCTAssertEqual(restored.method, .adaptive)
                XCTAssertEqual(WorkoutProgramCatalog.template(id: restored.sourceTemplateID)?.sessions.count, template.daysPerWeek)
                XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .fixed, trainingMaxKilograms: [:]))
                XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .adaptive, trainingMaxKilograms: [:]))
            }
        }
    }

    @MainActor
    func testAdaptiveProgramsCompleteAllTwelveWeeksAcrossEverySchedule() throws {
        let templates = WorkoutProgramCatalog.templates.filter { $0.defaultProgression == .adaptive }
            .flatMap { WorkoutProgramCatalog.scheduleVariants(for: $0) }
        let start = Date.now.addingTimeInterval(-90 * 86_400)
        for template in templates {
            let repository = DemoRepository()
            let plan = repository.startWorkoutProgram(
                template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
                method: .adaptive, preferredUnit: .kilograms, trainingMaxKilograms: [:]
            )
            for number in 1...12 {
                let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == number })
                let sessions = repository.workoutSessions.filter { $0.weekID == week.id }.sorted { $0.order < $1.order }
                XCTAssertEqual(sessions.count, template.daysPerWeek, template.id)
                for session in sessions {
                    let date = start.addingTimeInterval(Double((number - 1) * 7 + session.order) * 86_400)
                    let unit: UnitSystem = number.isMultiple(of: 2) ? .pounds : .kilograms
                    let workout = try XCTUnwrap(repository.startWorkout(
                        session: session, planID: plan.id, gymID: nil, bodyweight: nil, unit: unit, at: date
                    ))
                    XCTAssertEqual(workout.exercises.count, template.sessions[session.order].exercises.count, template.id)
                    if number > 1, session.order == 0 {
                        let expected = [50.0, 51, 52, 46.8, 53, 54, 55, 49.5, 56, 57, 58, 52.2][number - 1]
                        XCTAssertEqual(try XCTUnwrap(workout.exercises.first?.targetLoadKilograms), expected, accuracy: 0.001, "\(template.id), week \(number)")
                    }
                    for exercise in workout.exercises {
                        let numeric = exercise.targetReps.range(of: "^[0-9]+(-[0-9]+)?$", options: .regularExpression) != nil
                        let weighted = ExerciseTrackingKind(exercise.trackingType ?? "Weight + Reps") == .weightReps
                        if number > 1, numeric, weighted {
                            XCTAssertNotNil(exercise.targetLoadKilograms, "\(template.id), week \(number), \(exercise.exerciseName)")
                        }
                        let upperReps = exercise.targetReps.split(separator: "-").last.flatMap { Int($0) }
                        for var log in repository.workoutSetLogs where log.prescriptionID == exercise.id {
                            let kilograms = exercise.targetLoadKilograms ?? 50
                            log.weight = weighted ? (unit == .kilograms ? kilograms : RankingCalculator.kilogramsToPounds(kilograms)) : nil
                            log.reps = numeric ? try XCTUnwrap(upperReps) : 30
                            log.rpe = 10 - (exercise.targetRIR ?? 3)
                            log.isComplete = true
                            repository.updateWorkoutSetLog(log)
                        }
                    }
                    let completed = try XCTUnwrap(repository.finishActiveWorkout(effort: 3, notes: "", at: date.addingTimeInterval(3600)))
                    XCTAssertEqual(completed.sets.filter { $0.isComplete && !$0.isWarmup }.count, workout.exercises.reduce(0) { $0 + $1.targetSets })
                    XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: session.id, at: date.addingTimeInterval(7200)).map(\.targetLoadKilograms), workout.exercises.map(\.targetLoadKilograms))
                }
            }
            XCTAssertEqual(repository.completedWorkouts.filter { $0.sourcePlanID == plan.id }.count, 12 * template.daysPerWeek)
        }
    }

    @MainActor
    func testAdaptiveLoadRulesRequireComparableCompletePerformance() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "adaptive_strength_3d_12"))
        let prescription = try XCTUnwrap(repository.programPrescription(
            template.sessions[0].exercises[0], sessionID: UUID(), order: 0,
            templateID: template.id, templateVersion: template.version, sessionIndex: 0, exerciseIndex: 0, week: 1,
            method: .adaptive, trainingMaxKilograms: [:]
        ))
        var exercise = repository.exerciseSnapshot(prescription)
        let sets = (1...exercise.targetSets).map { number in
            WorkoutSetLog(id: UUID(), prescriptionID: exercise.id, performedAt: .now, setNumber: number,
                          weight: 100, reps: 6, rpe: 7, isWarmup: false, isComplete: true, recordedUnit: .kilograms)
        }
        func load(_ logs: [WorkoutSetLog]) -> Double? {
            WorkoutAdaptiveProgression.loadKilograms(for: exercise, sets: logs, unit: .kilograms)
        }
        XCTAssertEqual(load(sets), 101)
        XCTAssertEqual(load(sets), 101, "Repeated evaluation must not compound the increase")
        var changed = sets
        changed[0].reps = 5
        XCTAssertEqual(load(changed), 100)
        changed[0].reps = 3
        XCTAssertEqual(load(changed), 95)
        let lightSets = changed.map { log in
            var light = log
            light.weight = 0.5
            return light
        }
        XCTAssertEqual(load(lightSets), 0.5, "Rounding must never increase a load after missed reps")
        changed = sets
        changed[0].rpe = nil
        XCTAssertEqual(load(changed), 100)
        changed[0].rpe = 9
        XCTAssertEqual(load(changed), 100)
        changed = sets
        changed[0].isComplete = false
        XCTAssertEqual(load(changed), 100)
        changed = sets
        changed[0].weight = 90
        XCTAssertNil(load(changed), "Mixed working loads need manual selection")
        changed = sets
        changed[0].weight = .nan
        XCTAssertNil(load(changed))
        changed = sets.map { log in
            var converted = log
            converted.weight = RankingCalculator.kilogramsToPounds(100)
            converted.recordedUnit = .pounds
            return converted
        }
        XCTAssertEqual(try XCTUnwrap(load(changed)), 101, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(WorkoutAdaptiveProgression.loadKilograms(for: exercise, sets: sets, unit: .pounds)), 100 + RankingCalculator.poundsToKilograms(2.5), accuracy: 0.001)
        changed = sets
        var warmup = sets[0]
        warmup.isWarmup = true
        warmup.weight = 20
        changed.append(warmup)
        XCTAssertEqual(load(changed), 101)
        exercise.targetReps = "30-60 sec"
        XCTAssertNil(load(sets))
    }

    @MainActor
    func testAdaptiveTargetsUsePlanHistoryAndFreezeWhenWorkoutStarts() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "adaptive_strength_2d_12"))
        let start = Date.now.addingTimeInterval(-21 * 86_400)
        let plan = repository.startWorkoutProgram(
            template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .adaptive, preferredUnit: .kilograms, trainingMaxKilograms: [:]
        )
        func session(_ weekNumber: Int) throws -> WorkoutSession {
            let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == weekNumber })
            return try XCTUnwrap(repository.workoutSessions.first { $0.weekID == week.id && $0.order == 0 })
        }
        let firstSession = try session(1)
        let nextSession = try session(2)
        let firstWorkout = try XCTUnwrap(repository.startWorkout(session: firstSession, planID: plan.id, gymID: nil, bodyweight: nil, unit: .kilograms, at: start))
        let exercise = try XCTUnwrap(firstWorkout.exercises.first)
        for var log in repository.workoutSetLogs where log.prescriptionID == exercise.id {
            log.weight = 100
            log.reps = 6
            log.rpe = 7
            log.isComplete = true
            repository.updateWorkoutSetLog(log)
        }
        let completed = try XCTUnwrap(repository.finishActiveWorkout(effort: 3, notes: "", at: start.addingTimeInterval(3600)))
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms, 101)
        let nextWeek = try XCTUnwrap(repository.workoutWeeks.first { $0.id == nextSession.weekID })
        let presentation = ProgramStore(repository: repository).weekPresentation(
            for: nextWeek,
            workoutSetLogs: repository.workoutSetLogs,
            workoutSetLogsRevision: repository.workoutSetLogsRevision,
            completedWorkouts: repository.completedWorkouts,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            catalog: MockData.trainingExerciseLibrary,
            accountID: repository.currentProfile.id,
            customTrainingExercisesRevision: 0
        )
        XCTAssertEqual(presentation.prescriptionsBySessionID[nextSession.id]?.first?.targetLoadKilograms, 101,
                       "The plan summary must show the same suggested weight as the workout")
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: try session(4).id).first?.targetLoadKilograms, 90)
        XCTAssertNil(repository.workoutPrescriptions.first { $0.sessionID == nextSession.id }?.targetLoadKilograms, "Recommendations must not overwrite saved prescriptions")

        let started = try XCTUnwrap(repository.startWorkout(session: nextSession, planID: plan.id, gymID: nil, bodyweight: nil, unit: .pounds))
        XCTAssertEqual(started.exercises.first?.targetLoadKilograms, 101)
        let substitute = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })
        let substituted = try XCTUnwrap(repository.substituteActiveWorkoutExercise(currentExerciseID: try XCTUnwrap(started.exercises.first?.id), substitute: substitute))
        XCTAssertNil(substituted.targetLoadKilograms, "A substitute must not inherit another exercise's adaptive load")
        repository.discardActiveWorkout()
        _ = repository.startWorkout(session: nextSession, planID: plan.id, gymID: nil, bodyweight: nil, unit: .pounds)
        var edited = completed
        for index in edited.sets.indices { edited.sets[index].reps = 3 }
        repository.updateCompletedWorkout(edited)
        XCTAssertEqual(repository.activeWorkout?.exercises.first?.targetLoadKilograms, 101)
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms, 101)
        repository.discardActiveWorkout()
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms, 95)

        edited.completedAt = Date.now.addingTimeInterval(86_400)
        repository.updateCompletedWorkout(edited)
        XCTAssertNil(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms)
        edited.completedAt = completed.completedAt
        edited.sourcePlanID = UUID()
        repository.updateCompletedWorkout(edited)
        XCTAssertNil(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms)
        repository.updateCompletedWorkout(completed)
        var deload = completed
        deload.id = UUID()
        deload.sourceSessionID = try session(4).id
        deload.completedAt = Date.now.addingTimeInterval(-3600)
        for index in deload.sets.indices {
            deload.sets[index].weight = 20
            deload.sets[index].reps = 3
        }
        repository.completedWorkouts.insert(deload, at: 0)
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: try session(5).id).first?.targetLoadKilograms, 101, "Deload performance must not change the next block's working load")
        XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .fixed, trainingMaxKilograms: [:], at: start))
        XCTAssertNil(repository.resolvedWorkoutPrescriptions(sessionID: nextSession.id).first?.targetLoadKilograms)
    }

    @MainActor
    func testBeginnerLinearProgressionIncreasesHoldsAndResetsWithoutRPE() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "beginner_linear_strength_12"))
        let prescription = try XCTUnwrap(repository.programPrescription(
            template.sessions[0].exercises[0], sessionID: UUID(), order: 0,
            templateID: template.id, templateVersion: template.version, sessionIndex: 0, exerciseIndex: 0, week: 1,
            method: .linear, trainingMaxKilograms: [:]
        ))
        let exercise = repository.exerciseSnapshot(prescription)
        let success = (1...exercise.targetSets).map {
            WorkoutSetLog(id: UUID(), prescriptionID: exercise.id, performedAt: .now, setNumber: $0,
                          weight: 100, reps: 5, rpe: nil, isWarmup: false, isComplete: true, recordedUnit: .kilograms)
        }
        var missed = success
        missed[0].reps = 4
        func load(_ attempts: [[WorkoutSetLog]], deload: Bool = false) -> Double? {
            WorkoutAdaptiveProgression.linearLoadKilograms(
                history: attempts.map { (exercise, $0) }, unit: .kilograms, isDeload: deload
            )
        }
        XCTAssertEqual(load([success]), 102.5)
        XCTAssertEqual(load([missed]), 100)
        XCTAssertEqual(load([missed, missed]), 100)
        XCTAssertEqual(load([missed, missed, missed]), 90)
        XCTAssertEqual(load([missed, success, missed]), 100)
        XCTAssertEqual(load([success], deload: true), 90)
        var incomplete = success
        incomplete[0].isComplete = false
        XCTAssertEqual(load([incomplete]), 100)
        XCTAssertEqual(load([missed, incomplete, missed]), 100)
        var mixed = success
        mixed[0].weight = 95
        XCTAssertNil(load([mixed]))
        XCTAssertEqual(try XCTUnwrap(WorkoutAdaptiveProgression.linearLoadKilograms(
            history: [(exercise, success)], unit: .pounds, isDeload: false
        )), 100 + RankingCalculator.poundsToKilograms(5), accuracy: 0.001)
        XCTAssertEqual(template.availableProgressionMethods, [.linear, .fixed])
        XCTAssertFalse(try XCTUnwrap(WorkoutProgramCatalog.templates.first).availableProgressionMethods.contains(.linear))
    }

    @MainActor
    func testLinearProgressionUsesEarlierWorkoutsInTheSameWeek() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "beginner_linear_strength_12"))
        let start = Date.now.addingTimeInterval(-3 * 86_400)
        let plan = repository.startWorkoutProgram(
            template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .linear, preferredUnit: .kilograms, trainingMaxKilograms: [:]
        )
        let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 1 })
        let sessions = repository.workoutSessions.filter { $0.weekID == week.id }.sorted { $0.order < $1.order }
        let workout = try XCTUnwrap(repository.startWorkout(session: sessions[0], planID: plan.id, gymID: nil, bodyweight: nil, unit: .kilograms, at: start))
        let squat = try XCTUnwrap(workout.exercises.first)
        for var log in repository.workoutSetLogs where log.prescriptionID == squat.id {
            log.weight = 100
            log.reps = 5
            log.isComplete = true
            repository.updateWorkoutSetLog(log)
        }
        XCTAssertNotNil(repository.finishActiveWorkout(effort: 3, notes: "", at: start.addingTimeInterval(3600)))
        XCTAssertEqual(repository.resolvedWorkoutPrescriptions(sessionID: sessions[1].id).first?.targetLoadKilograms, 102.5)
        XCTAssertNil(repository.workoutPrescriptions.first { $0.sessionID == sessions[1].id }?.targetLoadKilograms)
        for number in 9...11 {
            XCTAssertEqual(WorkoutProgramCatalog.workingSetCount(for: template.id, baseSets: 3, sessionIndex: 0, exerciseIndex: 0, week: number), 3)
        }
    }

    @MainActor
    func testNewLibraryPlansRespectEquipmentAndExpressSetBudget() throws {
        for (id, equipment) in [("dumbbells_only_12", "Dumbbell"), ("machines_only_12", "Machine"), ("bodyweight_home_12", "Bodyweight")] {
            let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: id))
            for prescription in template.sessions.flatMap(\.exercises) {
                let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == prescription.exerciseID })
                XCTAssertEqual(exercise.equipmentGroup, equipment, exercise.name)
            }
        }
        let express = try XCTUnwrap(WorkoutProgramCatalog.template(id: "thirty_minute_full_body_12"))
        for session in express.sessions {
            XCTAssertEqual(session.exercises.count, 4)
            XCTAssertEqual(session.exercises.reduce(0) { $0 + $1.sets }, 8)
            XCTAssertTrue(session.exercises.allSatisfy { $0.restSeconds <= 90 })
        }
        let ppl = try XCTUnwrap(WorkoutProgramCatalog.template(id: "bodybuilding_push_pull_legs_3_day_12"))
        XCTAssertEqual(ppl.sessions.map(\.dayIndex), [2, 4, 6])
        XCTAssertEqual(ppl.daysPerWeek, 3)
    }

    func testAchievementCatalogHasExpandedGamificationMilestones() {
        XCTAssertGreaterThanOrEqual(MockData.achievements.count, 190)
        XCTAssertEqual(Set(MockData.achievements.map(\.title)).count, MockData.achievements.count)
    }

    func testOnboardingGymPickerScopesLargeDirectoryToSelectedLocation() {
        let gyms = (0..<998).map { index in
            Gym(
                id: UUID(),
                name: "Gym \(index)",
                city: index == 997 ? "Miami" : "Orlando",
                state: index == 997 ? "Florida" : "Florida",
                memberCount: 0,
                verifiedLiftCount: 0
            )
        } + [Gym(id: UUID(), name: "Alpha Miami", city: "Miami", state: "FL", memberCount: 0, verifiedLiftCount: 0)]

        let imported = gyms + [
            Gym(id: UUID(), name: "Imported Miami", city: "Miami", state: "FL", memberCount: 0, verifiedLiftCount: 0),
            Gym(id: UUID(), name: "Wrong state", city: "Miami", state: "NY", memberCount: 0, verifiedLiftCount: 0)
        ]
        let matches = OnboardingView.gymsMatchingLocation(imported, countryCode: "US", city: "miami", region: "FLORIDA")
        XCTAssertEqual(matches.map(\.name), ["Alpha Miami", "Gym 997", "Imported Miami"])
    }

    func testOnboardingMatchesGymWhenCanonicalCityUsesDiacritics() {
        let gym = Gym(id: UUID(), name: "Anytime Fitness", city: "Ghaziabad", state: "Uttar Pradesh", memberCount: 0, verifiedLiftCount: 0, countryCode: "IN")
        XCTAssertEqual(OnboardingView.gymsMatchingLocation([gym], countryCode: "IN", city: "Ghāziābād", region: "Uttar Pradesh"), [gym])
    }

    func testOnboardingIncludesDirectoryCitiesOnlyWithinSelectedCountryAndRegion() {
        let region = LaunchRegion(name: "São Paulo", cities: ["São Paulo"])
        let gym = Gym(id: UUID(), name: "Smart Fit", city: "Campinas", state: region.name, memberCount: 0, verifiedLiftCount: 0, countryCode: "BR")
        var other = gym
        other.countryCode = "MX"
        let gyms = [other, gym, gym]
        XCTAssertEqual(LaunchLocationCatalog.cityNames(in: region, countryCode: "BR", gyms: gyms), ["São Paulo", "Campinas"])
        XCTAssertEqual(LaunchLocationCatalog.cityNames(in: region, countryCode: "BR", gyms: [other]), ["São Paulo"])
        XCTAssertEqual(OnboardingView.gymsMatchingLocation([other, gym], countryCode: "BR", city: "Campinas", region: region.name), [gym])
        XCTAssertEqual(LaunchLocationCatalog.regionName("IN", countryCode: "BR"), "IN")
    }

    func testBundledExercisesHaveDetailedMuscleProfiles() {
        for exercise in MockData.trainingExerciseLibrary {
            let profile = exercise.muscleProfile
            XCTAssertNotNil(profile, exercise.name)
            XCTAssertFalse(profile?.primary.isEmpty ?? true, exercise.name)
            XCTAssertTrue(
                Set(profile?.primary ?? []).isDisjoint(with: Set(profile?.secondary ?? [])),
                "\(exercise.name) marks a muscle as both primary and secondary."
            )
        }
    }

    func testLegPressMuscleProfileDoesNotIncludeUpperBodyPressMuscles() throws {
        let legPress = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })
        let profile = legPress.resolvedMuscleProfile

        XCTAssertTrue(profile.primary.contains(.quads))
        XCTAssertTrue(profile.secondary.contains(.glutes))
        XCTAssertFalse(profile.secondary.contains(.triceps))
        XCTAssertFalse(profile.secondary.contains(.frontDelts))
    }

    func testDipMuscleProfileSeparatesPrimaryAndSecondaryMuscles() throws {
        let dip = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "machine_assisted_dip" })
        let profile = dip.resolvedMuscleProfile

        XCTAssertEqual(profile.primary, [.chest, .triceps])
        XCTAssertEqual(profile.secondary, [.frontDelts])
        XCTAssertEqual(profile.orientation, .split)
    }

    func testBackPullMuscleProfileKeepsArmsSecondary() throws {
        let pulldown = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "lat_pulldown" })
        let profile = pulldown.resolvedMuscleProfile

        XCTAssertEqual(profile.primary, [.lats])
        XCTAssertTrue(profile.secondary.contains(.upperBack))
        XCTAssertTrue(profile.secondary.contains(.biceps))
        XCTAssertFalse(profile.primary.contains(.biceps))
    }

    func testPressMuscleProfileKeepsChestPrimaryAndTricepsSecondary() throws {
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        let profile = bench.resolvedMuscleProfile

        XCTAssertEqual(profile.primary, [.chest])
        XCTAssertTrue(profile.secondary.contains(.frontDelts))
        XCTAssertTrue(profile.secondary.contains(.triceps))
    }

    func testExerciseLibraryFiltersUseORWithinAndANDBetweenCategories() throws {
        let cableFly = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "cable_fly" })
        let inclinePress = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "incline_db_press" })
        let latPulldown = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "lat_pulldown" })
        let filters = ExerciseLibraryFilterSelection(
            primaryMuscles: [.chest, .upperChest],
            equipment: ["Cable", "Dumbbell"]
        )

        XCTAssertTrue(filters.matches(cableFly))
        XCTAssertTrue(filters.matches(inclinePress))
        XCTAssertFalse(filters.matches(latPulldown))
        XCTAssertEqual(filters.activeCategoryCount, 2)
    }

    @MainActor
    func testExerciseLibraryStoreOwnsSearchSubstitutionsAndCustomExerciseCreation() throws {
        let repository = DemoRepository()
        let fixedID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let store = ExerciseLibraryStore(repository: repository, makeID: { fixedID })
        let bench = try XCTUnwrap(store.exercises.first { $0.id == "barbell_bench_press" })

        let filteredResults = store.search(
            query: "press",
            filters: ExerciseLibraryFilterSelection(
                primaryMuscles: [.chest, .upperChest],
                equipment: ["Dumbbell"]
            ),
            excludingIDs: [bench.id]
        )

        XCTAssertFalse(filteredResults.isEmpty)
        XCTAssertTrue(filteredResults.allSatisfy { $0.exercise.equipment == "Dumbbell" })
        XCTAssertFalse(filteredResults.contains { $0.exercise.id == bench.id })

        let substitutions = store.substitutionRecommendations(for: bench, limit: 5)
        XCTAssertFalse(substitutions.isEmpty)
        XCTAssertLessThanOrEqual(substitutions.count, 5)
        XCTAssertFalse(substitutions.contains { $0.exercise.id == bench.id })
        XCTAssertTrue(substitutions.allSatisfy { !$0.reasons.isEmpty })
        XCTAssertEqual(substitutions.map(\.score), substitutions.map(\.score).sorted(by: >))

        let custom = try XCTUnwrap(store.createCustomExercise(
            name: "  Split Cable Press  ",
            bodyPart: "Chest",
            equipment: "Cable",
            trackingType: "Weight + Reps",
            primaryMuscles: [.chest, .lats],
            secondaryMuscles: [.triceps, .chest]
        ))

        XCTAssertEqual(custom.id, "custom_\(fixedID.uuidString)")
        XCTAssertEqual(custom.name, "Split Cable Press")
        XCTAssertEqual(custom.resolvedMuscleProfile.primary, [.chest, .lats])
        XCTAssertEqual(custom.resolvedMuscleProfile.secondary, [.triceps])
        XCTAssertEqual(custom.resolvedMuscleProfile.orientation, .split)
        XCTAssertEqual(store.customExercises.first, custom)
        XCTAssertEqual(store.search(query: "Split Cable Press").first?.exercise.id, custom.id)
        let repsOnly = try XCTUnwrap(store.createCustomExercise(
            name: "Timed Bodyweight Hold",
            bodyPart: "Core",
            equipment: "Bodyweight",
            trackingType: "Reps Only"
        ))
        XCTAssertEqual(repsOnly.trackingType, "Reps Only")
        XCTAssertNil(store.createCustomExercise(
            name: "   ",
            bodyPart: "Chest",
            equipment: "Cable",
            trackingType: "Weight + Reps"
        ))

        repository.currentProfile.id = UUID()
        XCTAssertTrue(store.customExercises.isEmpty)
        XCTAssertTrue(store.exercises.contains { $0.id == "barbell_bench_press" })
    }

    @MainActor
    func testRepeatedExerciseLibrarySearchPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let exercises = (0..<5_000).map { index in
            TrainingExerciseCatalogItem(
                id: "exercise_\(index)",
                name: "Press Variation \(index)",
                bodyPart: index.isMultiple(of: 2) ? "Chest" : "Shoulders",
                workoutCategory: "Strength",
                defaultSets: 3,
                defaultReps: "8-12",
                symbolName: "dumbbell.fill",
                equipment: index.isMultiple(of: 3) ? "Dumbbell" : "Barbell"
            )
        }
        let store = ExerciseLibraryStore(repository: repository, bundledExercises: { exercises })
        let filters = ExerciseLibraryFilterSelection(equipment: ["Dumbbell"])
        _ = store.search(query: "press", filters: filters)
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = store.search(query: "press", filters: filters)
            }
        }
    }

    @MainActor
    func testRepeatedExerciseLibrarySectionProjectionPerformance() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let exercises = (0..<5_000).map { index in
            TrainingExerciseCatalogItem(
                id: "exercise_\(index)",
                name: "\(Character(UnicodeScalar(65 + index % 26)!)) Exercise \(index)",
                bodyPart: "Full Body",
                workoutCategory: "Strength",
                defaultSets: 3,
                defaultReps: "8-12",
                symbolName: "dumbbell.fill"
            )
        }
        let store = ExerciseLibraryStore(repository: repository, bundledExercises: { exercises })
        _ = store.searchPresentation(query: "")
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for _ in 0..<20 {
                _ = store.searchPresentation(query: "")
            }
        }
    }

    @MainActor
    func testExerciseCatalogIconRenderingPerformance() {
        let exercises = Array(MockData.trainingExerciseLibrary.prefix(50))
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            for exercise in exercises {
                let renderer = ImageRenderer(content: ExerciseCatalogIcon(exercise: exercise))
                renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
                renderer.scale = 1
                _ = renderer.uiImage
            }
        }
    }

    @MainActor
    func testExerciseCatalogIconUsesNeutralFallbackForWeakUnresolvedSymbols() {
        let exercise = TrainingExerciseCatalogItem(
            id: "unresolved_movement",
            name: "Unresolved Movement",
            bodyPart: "Other",
            workoutCategory: "Strength",
            defaultSets: 3,
            defaultReps: "8-12",
            symbolName: "dumbbell.fill"
        )
        let renderer = ImageRenderer(content: ExerciseCatalogIcon(exercise: exercise))
        renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
        renderer.scale = 1
        XCTAssertNotNil(renderer.uiImage)
    }

    @MainActor
    func testExerciseCatalogIconsRenderForFullBuiltInInventory() {
        let exercises = MockData.trainingExerciseLibrary
        XCTAssertGreaterThanOrEqual(exercises.count, 337)

        for exercise in exercises {
            for scheme in [ColorScheme.light, .dark] {
                let mode = scheme == .dark ? "dark" : "light"
                let renderer = ImageRenderer(
                    content: ExerciseCatalogIcon(exercise: exercise)
                        .environment(\.colorScheme, scheme)
                )
                renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
                renderer.scale = 1
                XCTAssertNotNil(
                    renderer.uiImage,
                    "Icon failed to render for \(exercise.id) in \(mode) mode"
                )
            }
        }
    }

    @MainActor
    func testExerciseCatalogContactSheetRendersForVisualReview() throws {
        let exercises = MockData.trainingExerciseLibrary
        let tile = CGSize(width: 180, height: 86)
        let columns = 4
        let rows = Int(ceil(Double(exercises.count) / Double(columns)))
        let canvasSize = CGSize(width: tile.width * CGFloat(columns), height: tile.height * CGFloat(rows))
        let appearances: [(name: String, scheme: ColorScheme, background: UIColor, foreground: UIColor)] = [
            ("light", .light, .white, .black),
            ("dark", .dark, .black, .white)
        ]

        for appearance in appearances {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
            let image = renderer.image { context in
                appearance.background.setFill()
                context.fill(CGRect(origin: .zero, size: canvasSize))

                for (index, exercise) in exercises.enumerated() {
                    let origin = CGPoint(
                        x: CGFloat(index % columns) * tile.width,
                        y: CGFloat(index / columns) * tile.height
                    )
                    let icon = ImageRenderer(
                        content: ExerciseCatalogIcon(exercise: exercise)
                            .environment(\.colorScheme, appearance.scheme)
                    )
                    icon.proposedSize = ProposedViewSize(width: 54, height: 54)
                    icon.scale = 1
                    icon.uiImage?.draw(in: CGRect(x: origin.x + 8, y: origin.y + 8, width: 54, height: 54))

                    let title = NSString(string: exercise.name)
                    title.draw(
                        at: CGPoint(x: origin.x + 68, y: origin.y + 30),
                        withAttributes: [
                            .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                            .foregroundColor: appearance.foreground
                        ]
                    )
                }
            }

            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("LiftRivals-exercise-icon-contact-sheet-\(appearance.name).png")
            try image.pngData()?.write(to: outputURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
        }
    }

    @MainActor
    func testCustomExerciseIconsUseMovementNamesInsteadOfGenericFallbacks() {
        let names = [
            "Custom Pull-Up",
            "Custom Goblet Squat",
            "Custom Romanian Deadlift",
            "Custom Plank",
            "Hammer Iso-Lateral Incline Press",
            "Farmer's Carry"
        ]
        for name in names {
            let exercise = TrainingExerciseCatalogItem(
                id: "custom_(name)",
                name: name,
                bodyPart: "Custom",
                workoutCategory: "Custom",
                defaultSets: 3,
                defaultReps: "8-12",
                symbolName: "dumbbell.fill",
                equipment: "Custom"
            )
            let renderer = ImageRenderer(content: ExerciseCatalogIcon(exercise: exercise))
            renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
            renderer.scale = 1
            XCTAssertNotNil(renderer.uiImage, "Custom icon failed to render for (name)")
        }
    }

    @MainActor
    func testCanonicalRankingExercisesResolveToCatalogIcons() {
        for rankingExercise in MockData.exercises {
            let catalogExercise = MockData.trainingExerciseLibrary.first {
                $0.rankingExerciseID == rankingExercise.id
                    || $0.id == rankingExercise.id
                    || (rankingExercise.id == "sumo_deadlift" && $0.id == "sumo_deadlift")
            }
            guard let catalogExercise else {
                XCTFail("Missing catalog icon mapping for ranking exercise \(rankingExercise.id)")
                continue
            }
            let renderer = ImageRenderer(content: ExerciseCatalogIcon(exercise: catalogExercise))
            renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
            renderer.scale = 1
            XCTAssertNotNil(renderer.uiImage, "Ranking icon failed to render for \(rankingExercise.id)")
        }
    }

    @MainActor
    func testNamedIconAuditExercisesRenderThroughSharedMovementOwner() {
        let auditedIDs = [
            "cable_face_pull", "cable_external_rotation", "cable_front_raise",
            "machine_abdominal_crunch", "dumbbell_fly", "dumbbell_calf_raise",
            "machine_front_lat_pulldown", "machine_lateral_neck_flexion",
            "machine_linear_45_leg_press", "cable_standing_row",
            "barbell_overhead_press", "machine_shoulder_press", "dumbbell_arnold_press",
            "barbell_military_press", "leg_press", "leg_extension", "cable_fly",
            "lat_pulldown", "seated_cable_row", "cable_crunch",
            "barbell_stiff_leg_deadlift", "barbell_wrist_curl", "band_pull_apart",
            "band_overhead_triceps_extension", "band_push_up", "bodyweight_dip"
        ]

        for id in auditedIDs {
            guard let exercise = MockData.trainingExerciseLibrary.first(where: { $0.id == id }) else {
                XCTFail("Missing audited exercise (id)")
                continue
            }
            let renderer = ImageRenderer(content: ExerciseCatalogIcon(exercise: exercise))
            renderer.proposedSize = ProposedViewSize(width: 54, height: 54)
            renderer.scale = 1
            XCTAssertNotNil(renderer.uiImage, "Shared icon renderer failed for (id)")
        }
    }

    @MainActor
    func testExerciseLibrarySearchCacheInvalidatesForCustomExercises() {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let store = ExerciseLibraryStore(repository: repository)
        let query = "Cached Custom Press"

        XCTAssertTrue(store.searchPresentation(query: query).sections.isEmpty)

        repository.addCustomTrainingExercise(TrainingExerciseCatalogItem(
            id: "custom_cached_press",
            name: query,
            bodyPart: "Chest",
            workoutCategory: "Custom",
            defaultSets: 3,
            defaultReps: "8-12",
            symbolName: "dumbbell.fill"
        ))

        let presentation = store.searchPresentation(query: query)
        XCTAssertEqual(presentation.results.map(\.exercise.id), ["custom_cached_press"])
        XCTAssertEqual(presentation.sections.flatMap(\.results).map(\.exercise.id), ["custom_cached_press"])
    }

    @MainActor
    func testStartingBundledProgramCreatesEditableTwelveWeekPlan() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        let plan = repository.startWorkoutProgram(
            template: template,
            startDate: .now,
            scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: template.defaultProgression,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        )
        let weeks = repository.workoutWeeks.filter { $0.planID == plan.id }
        let weekIDs = Set(weeks.map(\.id))
        let sessions = repository.workoutSessions.filter { weekIDs.contains($0.weekID) }

        XCTAssertEqual(weeks.count, 12)
        XCTAssertEqual(sessions.count, 12 * template.daysPerWeek)
        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id)?.weekNumber, 1)
        XCTAssertEqual(repository.workoutPlanProgressionSettings.first { $0.planID == plan.id }?.sourceTemplateID, template.id)
        XCTAssertEqual(Set(repository.workoutPrescriptions.filter { sessions.map(\.id).contains($0.sessionID) }.map(\.id)).count,
                       repository.workoutPrescriptions.filter { sessions.map(\.id).contains($0.sessionID) }.count)

        let rotationTemplate = try XCTUnwrap(WorkoutProgramCatalog.templates.first { $0.id == "bodybuilding_transformation_intermediate_advanced_12" })
        let rotationPlan = repository.startWorkoutProgram(
            template: rotationTemplate,
            startDate: .now,
            scheduledWeekdays: rotationTemplate.sessions.map(\.dayIndex),
            method: rotationTemplate.defaultProgression,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        )
        let weekFive = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == rotationPlan.id && $0.weekNumber == 5 })
        let weekSix = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == rotationPlan.id && $0.weekNumber == 6 })
        let weekFiveSession = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekFive.id })
        let weekSixSession = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekSix.id })
        let weekFiveExerciseIDs = Set(repository.workoutPrescriptions.filter { $0.sessionID == weekFiveSession.id }.map(\.exerciseID))
        let weekSixExerciseIDs = Set(repository.workoutPrescriptions.filter { $0.sessionID == weekSixSession.id }.map(\.exerciseID))
        XCTAssertNotEqual(weekFiveExerciseIDs, weekSixExerciseIDs)

        XCTAssertTrue(repository.changeWorkoutProgramProgression(
            planID: rotationPlan.id,
            method: .percentage,
            trainingMaxKilograms: [:]
        ))
        let updatedWeekSixExerciseIDs = Set(repository.workoutPrescriptions.filter { $0.sessionID == weekSixSession.id }.map(\.exerciseID))
        XCTAssertEqual(updatedWeekSixExerciseIDs, weekSixExerciseIDs)
    }

    @MainActor
    func testCurrentProgramWeekAdvancesFromThePlanStartDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let startDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 9)))
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        let plan = repository.startWorkoutProgram(
            template: template,
            startDate: startDate,
            scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: template.defaultProgression,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        )

        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id, at: startDate)?.weekNumber, 1)
        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id, at: calendar.date(byAdding: .day, value: 6, to: startDate)!)?.weekNumber, 1)
        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id, at: calendar.date(byAdding: .day, value: 7, to: startDate)!)?.weekNumber, 2)
    }

    @MainActor
    func testQueuedProgramsAdvanceBySessionOutcomeAndHistory() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = makePlannedRepository(workoutPersistenceStore: persistence)
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -14, to: .now))
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        let plan = repository.startWorkoutProgram(
            template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .fixed, preferredUnit: .pounds, trainingMaxKilograms: [:]
        )
        let programStore = ProgramStore(repository: repository)
        let weeks = programStore.weeks(planID: plan.id)
        let firstWeek = try XCTUnwrap(weeks.first)
        let weekTwo = try XCTUnwrap(weeks.dropFirst().first)
        let firstWeekSessions = programStore.sessions(week: firstWeek)
        let first = try XCTUnwrap(firstWeekSessions.first)
        let secondWeekSession = try XCTUnwrap(programStore.sessions(week: weekTwo).first)

        XCTAssertEqual(programStore.currentWeek(planID: plan.id)?.weekNumber, 3)
        let order = [secondWeekSession.id, first.id]
        XCTAssertTrue(programStore.setQueue(planID: plan.id, enabled: true, sessionIDs: order))
        XCTAssertEqual(programStore.currentWeek(planID: plan.id)?.id, weekTwo.id)

        let original = try XCTUnwrap(programStore.prescriptions(session: first).first)
        XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .rirRepRange, trainingMaxKilograms: [:]))
        XCTAssertNil(original.targetRIR)
        XCTAssertNotNil(programStore.prescriptions(session: first).first { $0.id == original.id }?.targetRIR)

        var completed = makeCompletedWorkout(completedAt: .now)
        completed.sourcePlanID = plan.id
        completed.sourceSessionID = secondWeekSession.id
        repository.completedWorkouts.append(completed)
        XCTAssertEqual(programStore.currentWeek(planID: plan.id)?.id, firstWeek.id)

        XCTAssertTrue(programStore.setQueue(planID: plan.id, enabled: true, sessionIDs: order, allowsAnyOrder: true))
        for session in firstWeekSessions.dropFirst() {
            repository.setWorkoutSessionOutcome(session, outcome: .rest)
        }
        XCTAssertEqual(programStore.currentWeek(planID: plan.id)?.id, firstWeek.id)
        repository.setWorkoutSessionOutcome(first, outcome: .skipped)
        let expectedWeek = programStore.sessions(week: weekTwo).count > 1 ? weekTwo : weeks[2]
        XCTAssertEqual(programStore.currentWeek(planID: plan.id)?.id, expectedWeek.id)
        repository.persistWorkoutSnapshot()
        let reloadedStore = ProgramStore(repository: DemoRepository(workoutPersistenceStore: persistence))
        XCTAssertEqual(reloadedStore.currentWeek(planID: plan.id)?.id, expectedWeek.id)
    }

    @MainActor
    func testProgressionChangeUpdatesRotatedSlotsAndPreservesEditedAndRecordedWork() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "bodybuilding_transformation_intermediate_advanced_12"))
        let plan = repository.startWorkoutProgram(
            template: template, startDate: .now, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .fixed, preferredUnit: .pounds, trainingMaxKilograms: [:]
        )
        let store = ProgramStore(repository: repository)
        let weekSix = try XCTUnwrap(store.weeks(planID: plan.id).first { $0.weekNumber == 6 })
        let weekSeven = try XCTUnwrap(store.weeks(planID: plan.id).first { $0.weekNumber == 7 })
        let session = try XCTUnwrap(store.sessions(week: weekSix).first)
        let slots = store.prescriptions(session: session)
        let baseSlots = template.sessions[session.order].exercises
        var rotated = try XCTUnwrap(slots.first { baseSlots[$0.order].exerciseID != $0.exerciseID })
        var edited = try XCTUnwrap(slots.first { $0.id != rotated.id })
        swap(&rotated.order, &edited.order)
        repository.updateWorkoutPrescription(rotated)
        edited.exerciseID = "barbell_bench_press"
        edited.targetRIR = 1
        repository.updateWorkoutPrescription(edited)
        let active = try XCTUnwrap(store.sessions(week: weekSix).dropFirst().first)
        var movedSession = session
        movedSession.order = 99
        repository.updateWorkoutSession(movedSession)
        let activeBefore = store.prescriptions(session: active)
        XCTAssertNotNil(repository.startWorkout(session: active, planID: plan.id, gymID: nil, bodyweight: nil, unit: .pounds))
        let completedSession = try XCTUnwrap(store.sessions(week: weekSeven).first)
        let completedBefore = store.prescriptions(session: completedSession)
        var recorded = makeCompletedWorkout(completedAt: .now)
        recorded.sourcePlanID = plan.id
        recorded.sourceSessionID = completedSession.id
        repository.completedWorkouts.append(recorded)

        XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .percentage,
                                                                 trainingMaxKilograms: [rotated.exerciseID: 100]))
        let updated = try XCTUnwrap(store.prescriptions(session: session).first { $0.id == rotated.id })
        let percentage = WorkoutProgramCatalog.percentage(for: 6, exerciseID: rotated.exerciseID,
                                                          templateID: template.id, sessionIndex: session.order)
        XCTAssertEqual(updated.trainingMaxPercentage, percentage)
        XCTAssertEqual(updated.targetLoadKilograms, 100 * percentage)
        XCTAssertEqual(updated.order, rotated.order)
        XCTAssertEqual(store.prescriptions(session: session).first { $0.id == edited.id }, edited)
        XCTAssertEqual(store.prescriptions(session: active), activeBefore)
        XCTAssertEqual(store.prescriptions(session: completedSession), completedBefore)
    }

    @MainActor
    func testProgressionChangeResolvesBundledSessionsThatShareAName() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "three_month_foundation_shape_12", version: 1))
        let plan = repository.startWorkoutProgram(
            template: template, startDate: .now, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .fixed, preferredUnit: .pounds, trainingMaxKilograms: [:]
        )
        let store = ProgramStore(repository: repository)
        let week = try XCTUnwrap(store.weeks(planID: plan.id).first { $0.weekNumber == 6 })
        let sessions = store.sessions(week: week)
        let first = try XCTUnwrap(sessions.first { $0.order == 0 })
        let third = try XCTUnwrap(sessions.first { $0.order == 2 })
        XCTAssertEqual(first.name, third.name)
        let kickback = try XCTUnwrap(store.prescriptions(session: third).first { $0.exerciseID == "cable_kickback" })

        XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .rirRepRange, trainingMaxKilograms: [:]))
        let updated = try XCTUnwrap(store.prescriptions(session: third).first { $0.id == kickback.id })
        XCTAssertEqual(updated.reps, kickback.reps)
        XCTAssertEqual(updated.sets, kickback.sets)
        XCTAssertEqual(updated.targetRIR, WorkoutProgramCatalog.rirTarget(for: week.weekNumber))
    }

    @MainActor
    func testProgressionChangePreservesActiveWeekAndUpdatesFutureWeeks() throws {
        let repository = DemoRepository()
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first { $0.id == "beginner_powerlifting_12" })
        let plan = repository.startWorkoutProgram(
            template: template,
            startDate: .now,
            scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .fixed,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        )
        let weekOne = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 1 })
        let weekTwo = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == 2 })
        let weekOneSession = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekOne.id })
        let weekTwoSession = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekTwo.id })
        let weekOnePrescriptionID = try XCTUnwrap(repository.workoutPrescriptions.first { $0.sessionID == weekOneSession.id }?.id)
        let weekTwoPrescriptionID = try XCTUnwrap(repository.workoutPrescriptions.first { $0.sessionID == weekTwoSession.id }?.id)
        let weekTwoExerciseName = try XCTUnwrap(repository.workoutPrescriptions.first { $0.id == weekTwoPrescriptionID }?.exerciseName)
        let originalMirroredEntry = try XCTUnwrap(repository.workoutEntries.first {
            $0.planID == plan.id && $0.week == 2 && $0.workout == weekTwoSession.name && $0.exercise == weekTwoExerciseName
        })
        let templateExerciseIDs = Set(template.sessions.flatMap(\.exercises).map(\.exerciseID))
        let trainingMax = Dictionary(uniqueKeysWithValues: templateExerciseIDs.map { ($0, 100.0) })

        XCTAssertNotNil(repository.startWorkout(session: weekOneSession, planID: plan.id, gymID: nil, bodyweight: nil, unit: .pounds))
        XCTAssertTrue(repository.changeWorkoutProgramProgression(planID: plan.id, method: .percentage, trainingMaxKilograms: trainingMax))

        XCTAssertNil(repository.workoutPrescriptions.first { $0.id == weekOnePrescriptionID }?.targetRIR)
        XCTAssertNotNil(repository.workoutPrescriptions.first { $0.id == weekTwoPrescriptionID }?.trainingMaxPercentage)

        let updatedPrescription = try XCTUnwrap(repository.workoutPrescriptions.first { $0.id == weekTwoPrescriptionID })
        let mirroredEntry = try XCTUnwrap(repository.workoutEntries.first {
            $0.planID == plan.id && $0.week == 2 && $0.workout == weekTwoSession.name && $0.exercise == weekTwoExerciseName
        })
        XCTAssertEqual(mirroredEntry.targetSets, updatedPrescription.sets)
        XCTAssertEqual(mirroredEntry.targetReps, updatedPrescription.reps)
        XCTAssertEqual(mirroredEntry.targetReps, originalMirroredEntry.targetReps)
    }

    @MainActor
    func testVersionTwoWorkoutSnapshotDecodesWithProgressionDefaults() throws {
        let store = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: store)
        let template = try XCTUnwrap(WorkoutProgramCatalog.templates.first)
        _ = repository.startWorkoutProgram(
            template: template,
            startDate: .now,
            scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: template.defaultProgression,
            preferredUnit: .pounds,
            trainingMaxKilograms: [:]
        )
        let snapshot = try XCTUnwrap(store.snapshot)
        let encoded = try JSONEncoder().encode(snapshot)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["schemaVersion"] = 2
        object.removeValue(forKey: "planProgressionSettings")
        object.removeValue(forKey: "strainEntries")
        object.removeValue(forKey: "injuryEntries")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(WorkoutPersistenceSnapshot.self, from: legacyData)

        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertNil(decoded.planProgressionSettings)
        XCTAssertNil(decoded.strainEntries)
        XCTAssertNil(decoded.injuryEntries)
    }

    @MainActor
    func testVersionNineMigrationRemovesUntouchedPrivateSeedAndIsIdempotent() throws {
        let bootstrapStore = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrapStore)
        var snapshot = try XCTUnwrap(bootstrapStore.snapshot)
        let seed = PersonalWorkoutPlanCatalog.makeSeed(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        snapshot.schemaVersion = 9
        snapshot.plans = [seed.plan]
        snapshot.phases = seed.phases
        snapshot.weeks = seed.weeks
        snapshot.sessions = seed.sessions
        snapshot.prescriptions = seed.prescriptions

        let migrationStore = InMemoryWorkoutPersistenceStore(snapshot: snapshot)
        let migrated = DemoRepository(workoutPersistenceStore: migrationStore)

        XCTAssertFalse(migrated.workoutPlans.contains { $0.id == PersonalWorkoutPlanCatalog.planID })
        XCTAssertEqual(migrationStore.snapshot?.schemaVersion, WorkoutPersistenceSnapshot.currentVersion)

        let relaunched = DemoRepository(workoutPersistenceStore: migrationStore)
        XCTAssertFalse(relaunched.workoutPlans.contains { $0.id == PersonalWorkoutPlanCatalog.planID })
        XCTAssertEqual(migrationStore.snapshot?.schemaVersion, WorkoutPersistenceSnapshot.currentVersion)
    }

    @MainActor
    func testVersionNineMigrationPreservesModifiedPrivateSeed() throws {
        let bootstrapStore = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrapStore)
        var snapshot = try XCTUnwrap(bootstrapStore.snapshot)
        var seed = PersonalWorkoutPlanCatalog.makeSeed(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        seed.plan.notes += " User customization."
        snapshot.schemaVersion = 9
        snapshot.plans = [seed.plan]
        snapshot.phases = seed.phases
        snapshot.weeks = seed.weeks
        snapshot.sessions = seed.sessions
        snapshot.prescriptions = seed.prescriptions

        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore(snapshot: snapshot))

        XCTAssertEqual(repository.workoutPlans.first?.notes, seed.plan.notes)
        XCTAssertEqual(repository.workoutWeeks.count, seed.weeks.count)
        XCTAssertEqual(repository.workoutPrescriptions.count, seed.prescriptions.count)
    }

    @MainActor
    func testVersionNineMigrationDoesNotDeletePlansByNameOrUnrelatedLegacyEntries() throws {
        let bootstrapStore = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrapStore)
        var snapshot = try XCTUnwrap(bootstrapStore.snapshot)
        let planID = UUID()
        let plan = WorkoutPlan(
            id: planID,
            name: "Robert Hypertrophy Block",
            createdAt: .now,
            goal: "Personal training"
        )
        let entry = WorkoutExerciseEntry(
            id: UUID(), planID: planID, week: 1, date: .now, day: "Monday",
            workout: "Upper", exercise: "Cable Row", muscleGroup: "Back",
            targetSets: 3, targetReps: "8-12", sets: [], isDone: false, notes: ""
        )
        snapshot.schemaVersion = 9
        snapshot.plans = [plan]
        snapshot.legacyEntries = [entry]

        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore(snapshot: snapshot))

        XCTAssertEqual(repository.workoutPlans, [plan])
        XCTAssertEqual(repository.workoutEntries, [entry])
    }

    @MainActor
    func testVersionNineMigrationRemovesUntouchedDefaultWorkoutSeed() throws {
        let bootstrapStore = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrapStore)
        var snapshot = try XCTUnwrap(bootstrapStore.snapshot)
        let planID = MockData.defaultWorkoutPlanID
        let phase = WorkoutPhase(
            id: UUID(), planID: planID, name: "Base Phase", order: 0,
            goal: "Build strength and muscle.", durationWeeks: 1
        )
        let week = WorkoutWeek(
            id: UUID(), planID: planID, phaseID: phase.id, weekNumber: 1,
            title: "Week 1", notes: ""
        )
        let session = WorkoutSession(
            id: UUID(), weekID: week.id, day: "Monday", name: "Strength Session",
            order: 0, notes: ""
        )
        let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: session.id, exerciseID: exercise.id,
            exerciseName: exercise.name, bodyPart: exercise.bodyPart, equipment: exercise.equipment,
            sets: 3, reps: "6-8", restSeconds: 120, order: 0, notes: "",
            muscleProfile: exercise.resolvedMuscleProfile
        )
        let log = WorkoutSetLog(
            id: UUID(), prescriptionID: prescription.id, performedAt: .now,
            setNumber: 1, weight: 135, reps: 8, rpe: 7,
            isWarmup: false, isComplete: true, recordedUnit: .pounds
        )
        snapshot.schemaVersion = 9
        snapshot.plans = [WorkoutPlan(
            id: planID, name: "Strength Foundations", createdAt: .now,
            goal: "Build strength and muscle."
        )]
        snapshot.phases = [phase]
        snapshot.weeks = [week]
        snapshot.sessions = [session]
        snapshot.prescriptions = [prescription]
        snapshot.setLogs = [log]

        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore(snapshot: snapshot))

        XCTAssertTrue(repository.workoutPlans.isEmpty)
        XCTAssertTrue(repository.workoutSetLogs.isEmpty)
    }

    func testExerciseSearchFindsGenericMachineChestPressThroughBrandAlias() throws {
        let results = ExerciseCatalogSearch.search(
            exercises: MockData.trainingExerciseLibrary,
            query: "Hammer Strength Chest Press"
        )

        XCTAssertEqual(results.first?.exercise.id, "machine_chest_press")
        XCTAssertEqual(results.first?.kind, .aliasExact)
        XCTAssertNotNil(results.first?.reasonLabel)
    }

    @MainActor
    func testStartingWorkoutCopiesGlobalRestPreferenceIntoWorkoutOverride() throws {
        let repository = makePlannedRepository()
        repository.workoutPreferences.defaultRestTimerEnabled = false
        let session = try XCTUnwrap(repository.workoutSessions.first)

        let workout = try XCTUnwrap(
            repository.startWorkout(session: session, planID: nil, gymID: nil, bodyweight: nil, unit: .pounds)
        )

        XCTAssertFalse(workout.automaticRestTimerEnabled)
        let store = ActiveWorkoutStore(repository: repository)
        store.setDefaultRestTimerEnabled(true)
        store.setAdaptiveRestTimerEnabled(true)
        repository.currentProfile.preferredUnit = .kilograms
        XCTAssertFalse(try XCTUnwrap(repository.activeWorkout).automaticRestTimerEnabled,
                       "Defaults must not turn on the active workout's timer")
        XCTAssertEqual(repository.activeWorkout?.unit, .pounds,
                       "Changing display preferences must not reinterpret an active workout's weights")
        XCTAssertTrue(repository.workoutPreferences.defaultRestTimerEnabled)
        XCTAssertTrue(repository.workoutPreferences.adaptiveRestTimerEnabled == true)
        XCTAssertFalse(repository.workoutPreferences.automaticallySubmitVideoBackedPRs)
        XCTAssertNil(repository.workoutPreferences.workoutDayRemindersEnabled)
        XCTAssertNil(repository.workoutPreferences.missedWorkoutRemindersEnabled)
    }

    @MainActor
    func testCopyLastSetPreservesEditedSetsAndDoesNotCompleteDrafts() throws {
        let repository = makePlannedRepository()
        let prescription = try XCTUnwrap(repository.workoutPrescriptions.first { $0.sets >= 3 })
        let session = try XCTUnwrap(repository.workoutSessions.first { $0.id == prescription.sessionID })
        let workout = try XCTUnwrap(repository.startWorkout(session: session, planID: nil, gymID: nil, bodyweight: nil, unit: .pounds))
        let exercise = try XCTUnwrap(workout.exercises.first { $0.sourcePrescriptionID == prescription.id })
        let store = ActiveWorkoutStore(repository: repository)
        var logs = store.setLogs(for: exercise)
        for index in logs.indices {
            logs[index].weight = nil
            logs[index].reps = nil
            logs[index].isComplete = false
            logs[index].isWarmup = false
            repository.updateWorkoutSetLog(logs[index])
        }
        logs[0].reps = 8
        logs[0].weight = 135
        logs[0].isComplete = true
        repository.updateWorkoutSetLog(logs[0])
        logs[1].reps = 6
        repository.updateWorkoutSetLog(logs[1])
        store.copyLastCompletedSetToEmptySets(in: exercise)
        let updated = store.setLogs(for: exercise)
        XCTAssertEqual(updated[1].reps, 6)
        XCTAssertNil(updated[1].weight)
        XCTAssertEqual(updated[2].reps, 8)
        XCTAssertEqual(updated[2].weight, 135)
        XCTAssertFalse(updated[2].isComplete)
    }

    @MainActor
    func testAutomaticCompletionCompletesPreviousSetOnceValuesExist() throws {
        let repository = makePlannedRepository()
        let prescription = try XCTUnwrap(repository.workoutPrescriptions.first { $0.sets >= 2 })
        let session = try XCTUnwrap(repository.workoutSessions.first { $0.id == prescription.sessionID })
        let workout = try XCTUnwrap(
            repository.startWorkout(session: session, planID: nil, gymID: nil, bodyweight: nil, unit: .pounds)
        )
        let exercise = try XCTUnwrap(workout.exercises.first { $0.sourcePrescriptionID == prescription.id })
        var first = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id && $0.prescriptionID == exercise.id && $0.setNumber == 1 })
        let second = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == workout.id && $0.prescriptionID == exercise.id && $0.setNumber == 2 })
        first.reps = 8
        first.weight = 135
        repository.updateWorkoutSetLog(first)

        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))
        XCTAssertTrue(appState.attemptAutomaticCompletion(before: second))
        let updated = try XCTUnwrap(repository.workoutSetLogs.first { $0.id == first.id })
        XCTAssertTrue(updated.isComplete)
        XCTAssertEqual(updated.completionSource, .automatic)
    }

    func testTrainingExerciseLibraryDoesNotAssignGenericDemoMedia() {
        let genericDemoIDs: Set<String> = [
            "demo-horizontal-press",
            "demo-vertical-press",
            "demo-horizontal-pull",
            "demo-vertical-pull",
            "demo-squat",
            "demo-hinge",
            "demo-lunge",
            "demo-curl",
            "demo-extension",
            "demo-shoulder",
            "demo-calf",
            "demo-core",
            "demo-carry",
            "demo-general"
        ]
        let exercisesWithGenericMedia = MockData.trainingExerciseLibrary.filter {
            $0.demonstrationMediaID.map(genericDemoIDs.contains) ?? false
        }

        XCTAssertTrue(exercisesWithGenericMedia.isEmpty, "Generic demo media remains on: \(exercisesWithGenericMedia.map(\.id))")
    }

    func testExerciseGuidanceUsesCuratedEntriesAndPatternFallbacks() throws {
        let bench = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })
        let calfRaise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "machine_standing_calf_raise" })

        XCTAssertEqual(bench.guidance?.steps.count, 3)
        XCTAssertFalse(try XCTUnwrap(bench.guidance?.summary).isEmpty)
        XCTAssertEqual(calfRaise.guidance?.steps.count, 3)
        XCTAssertFalse(try XCTUnwrap(calfRaise.guidance?.summary).isEmpty)
    }

    func testExtensionGuidanceMatchesTheTargetJointAndMuscles() throws {
        for id in ["machine_45_back_extension", "machine_back_extension", "bw_back_extension", "machine_reverse_hyper", "bw_reverse_hyper"] {
            let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == id })
            XCTAssertEqual(exercise.movementPattern, .hinge, id)
            XCTAssertFalse(try XCTUnwrap(exercise.guidance?.summary).contains("triceps"), id)
        }
        let overhead = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "dumbbell_single_arm_overhead_extension" })
        XCTAssertEqual(overhead.movementPattern, .elbowExtension)
        let closeGripPress = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "bb_close_grip_bench" })
        XCTAssertEqual(closeGripPress.movementPattern, .horizontalPress)
        let legExtension = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_extension" })
        XCTAssertTrue(try XCTUnwrap(legExtension.guidance?.steps).contains { $0.contains("knees") })
        XCTAssertTrue(RepDBExerciseMedia.imageURLs(for: "machine_45_back_extension").isEmpty)
        XCTAssertFalse(RepDBExerciseMedia.imageURLs(for: "machine_back_extension").isEmpty)
    }

    func testExerciseLibraryHasExplicitTrackingAndRankingEligibility() throws {
        let library = MockData.trainingExerciseLibrary
        let validTrackingTypes: Set<String> = ["Weight + Reps", "Bodyweight Reps", "Assisted Bodyweight", "Reps Only", "Time", "Weight + Time"]
        let validRankingIDs = Set(MockData.exercises.map(\.id))

        XCTAssertTrue(library.allSatisfy { validTrackingTypes.contains($0.trackingType) })
        XCTAssertTrue(library.compactMap(\.rankingExerciseID).allSatisfy(validRankingIDs.contains))
        XCTAssertEqual(try XCTUnwrap(library.first { $0.id == "barbell_bench_press" }).rankingEligibilityLabel, "Counts toward rankings")
        XCTAssertEqual(try XCTUnwrap(library.first { $0.id == "machine_chest_press" }).rankingEligibilityLabel, "Workout progress only")
        XCTAssertTrue(MockData.exercises.contains { $0.id == "dumbbell_bench_press" })
        XCTAssertEqual(try XCTUnwrap(library.first { $0.id == "dumbbell_bench_press" }).rankingExerciseID, "dumbbell_bench_press")
    }

    @MainActor
    func testExerciseHistoryAndRecordsUseCompletedWorkingSetsInKilograms() throws {
        let repository = DemoRepository()
        repository.completedWorkouts = [
            makeExerciseHistoryWorkout(
                completedAt: Date(timeIntervalSince1970: 1_000),
                unit: .kilograms,
                sets: [
                    (weight: 100, reps: 5, warmup: false, complete: true),
                    (weight: 200, reps: 1, warmup: true, complete: true),
                    (weight: 120, reps: 5, warmup: false, complete: false)
                ]
            ),
            makeExerciseHistoryWorkout(
                completedAt: Date(timeIntervalSince1970: 2_000),
                unit: .pounds,
                sets: [(weight: 242.508, reps: 3, warmup: false, complete: true)]
            )
        ]
        let appState = AppState(repository: repository, serviceContainer: .demo(repository: repository))

        let history = appState.exerciseHistory(for: "barbell_bench_press")
        let records = appState.exerciseRecords(for: "barbell_bench_press")

        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(try XCTUnwrap(records.heaviestWeightKilograms), 110, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(records.bestSetVolumeKilograms), 500, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(records.bestSessionVolumeKilograms), 500, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(records.bestEstimatedOneRepMaxKilograms), 121, accuracy: 0.01)
        XCTAssertEqual(records.mostRepetitions, 5)
    }

    @MainActor
    func testHighRepHistorySelectsHighestVolumeWithoutInventingAnEstimate() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var workout = makeExerciseHistoryWorkout(
            completedAt: .now, unit: .pounds,
            sets: [(38.8, 12, false, true), (60.5, 12, false, true), (77, 15, false, true),
                   (500, 5, true, true), (500, 5, false, false)]
        )
        // Equivalent units must not change which set wins.
        workout.sets[2].weight = RankingCalculator.poundsToKilograms(77)
        workout.sets[2].recordedUnit = .kilograms
        repository.completedWorkouts = [workout]
        let store = TrainingProgressStore(repository: repository)
        let entry = try XCTUnwrap(store.exerciseHistory(for: "barbell_bench_press").first)
        XCTAssertEqual(try XCTUnwrap(entry.bestWeightKilograms), RankingCalculator.poundsToKilograms(77), accuracy: 0.001)
        XCTAssertEqual(entry.bestRepetitions, 15)
        XCTAssertNil(entry.estimatedOneRepMaxKilograms)
        XCTAssertEqual(try XCTUnwrap(store.exerciseRecords(for: "barbell_bench_press").bestSetVolumeKilograms), RankingCalculator.poundsToKilograms(77) * 15, accuracy: 0.001)

        workout.sets.reverse()
        repository.completedWorkouts = [workout]
        XCTAssertEqual(store.exerciseHistory(for: "barbell_bench_press").first?.bestWeightKilograms, entry.bestWeightKilograms)
        XCTAssertEqual(store.exerciseHistory(for: "barbell_bench_press").first?.bestRepetitions, 15)

        workout.sets.append(contentsOf: makeExerciseHistoryWorkout(
            completedAt: .now, unit: .kilograms, sets: [(40, 5, false, true)]
        ).sets.map { original in
            var set = original
            set.prescriptionID = workout.exercises[0].id
            set.workoutID = workout.id
            return set
        })
        repository.completedWorkouts = [workout]
        let eligible = try XCTUnwrap(store.exerciseHistory(for: "barbell_bench_press").first)
        XCTAssertEqual(eligible.bestRepetitions, 5)
        XCTAssertEqual(try XCTUnwrap(eligible.estimatedOneRepMaxKilograms), RankingCalculator.epleyOneRepMax(weight: 40, repetitions: 5), accuracy: 0.001)
    }

    func testMachineSetupAppliesToWeightedMachinesAndCablesOnly() throws {
        for id in ["leg_press", "seated_cable_row", "machine_pullover", "cable_pullover"] {
            let exercise = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == id })
            XCTAssertTrue(MachineLoadType.applies(to: exercise.equipment, trackingType: exercise.trackingType), id)
        }
        let dumbbell = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "dumbbell_pullover" })
        XCTAssertFalse(MachineLoadType.applies(to: dumbbell.equipment, trackingType: dumbbell.trackingType))
        XCTAssertFalse(MachineLoadType.applies(to: "Barbell", trackingType: "Weight + Reps"))
        XCTAssertFalse(MachineLoadType.applies(to: "Machine", trackingType: "Time"))
        XCTAssertTrue(MachineLoadType.applies(to: "Smith Machine", trackingType: "Weight + Reps"))
        XCTAssertTrue(MachineLoadType.applies(to: "Machine", trackingType: "Assisted Bodyweight"))
    }

    @MainActor
    func testProgressSetupFilterSeparatesDailyPointsComparisonsRecapsAndCache() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date.now
        let setups: [MachineLoadType?] = [.plateLoaded, .stackLoaded, .other, nil]
        var workouts: [CompletedWorkout] = []
        for daysAgo in [2, 1] {
            var workout = makeExerciseHistoryWorkout(
                completedAt: now.addingTimeInterval(-Double(daysAgo) * 86_400), unit: .kilograms,
                sets: [(10, 5, false, true)]
            )
            let template = workout.exercises[0]
            let templateSet = workout.sets[0]
            workout.exercises = []
            workout.sets = []
            for (index, setup) in setups.enumerated() {
                var exercise = template
                exercise.id = UUID()
                exercise.exerciseID = "leg_press"
                exercise.exerciseName = "Leg Press"
                exercise.equipment = "Machine"
                exercise.machineLoadType = setup
                var set = templateSet
                set.id = UUID()
                set.prescriptionID = exercise.id
                set.weight = Double((index + 1) * 50 + (3 - daysAgo))
                workout.exercises.append(exercise)
                workout.sets.append(set)
            }
            workouts.append(workout)
        }
        let freeWeight = makeExerciseHistoryWorkout(completedAt: now.addingTimeInterval(-86_400), unit: .kilograms, sets: [(80, 5, false, true)])
        repository.completedWorkouts = workouts + [freeWeight]
        let store = TrainingProgressStore(repository: repository)
        let interval = DateInterval(start: now.addingTimeInterval(-3 * 86_400), end: now)
        // Revisit plate-loaded after the other filters to exercise cache invalidation.
        for setup in setups + [.plateLoaded] {
            let filter = ExerciseHistorySetupFilter.setup(setup)
            let index = try XCTUnwrap(setups.firstIndex { $0 == setup })
            let expected = [Double((index + 1) * 50 + 1), Double((index + 1) * 50 + 2)]
            let points = store.exerciseProgressPoints(for: "leg_press", preferredUnit: .kilograms, setupFilter: filter)
            XCTAssertEqual(points.map(\.weight), expected)
            XCTAssertEqual(store.recentExerciseTrend(for: "leg_press", referenceDate: now, days: 30, setupFilter: filter).map(\.weight), expected)
            let performances = store.exercisePerformances(since: interval.start, setupFilter: filter)
            XCTAssertEqual(performances["leg_press"]?.count, 2)
            XCTAssertTrue(performances["leg_press", default: []].allSatisfy { $0.exercise.machineLoadType == setup })
            XCTAssertEqual(performances["barbell_bench_press"]?.count, 1, "Machine filters must not hide free-weight work")
            let comparison = try XCTUnwrap(performances["leg_press"]?.periodComparison)
            XCTAssertEqual(comparison.earlier.exercise.machineLoadType, setup)
            XCTAssertEqual(comparison.latest.exercise.machineLoadType, setup)
            let recap = try XCTUnwrap(store.recapExerciseTrends(in: interval, setupFilter: filter).first { $0.exercise.id == "leg_press" })
            XCTAssertEqual(recap.points.map(\.weight), expected)
            XCTAssertEqual(store.exerciseRecords(for: "leg_press", setupFilter: filter).heaviestWeightKilograms, expected.last)
        }
        XCTAssertEqual(repository.completedWorkouts, workouts + [freeWeight])
    }

    @MainActor
    func testWorkoutSetupChangesRefreshPreviousSetsWithoutChangingLoggedValues() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var history: [CompletedWorkout] = []
        for (index, setup) in MachineLoadType.allCases.enumerated() {
            var workout = makeExerciseHistoryWorkout(completedAt: .now.addingTimeInterval(-Double(index + 1) * 86_400), unit: .kilograms, sets: [(Double(50 + index * 10), 8, false, true)])
            workout.exercises[0].exerciseID = "leg_press"
            workout.exercises[0].equipment = "Machine"
            workout.exercises[0].machineLoadType = setup
            history.append(workout)
        }
        repository.completedWorkouts = history
        let store = ActiveWorkoutStore(repository: repository)
        _ = try XCTUnwrap(store.startFreestyle(gymID: nil, bodyweight: nil, unit: .kilograms))
        store.addExercises([try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })])
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        var log = try XCTUnwrap(store.setLogs(for: exercise).first)
        log.weight = 75
        log.reps = 10
        log.rpe = 8
        log.isComplete = true
        store.updateSet(log)
        let originalSets = store.setLogs(for: exercise)
        XCTAssertEqual(store.displayState.exercises.first?.machineLoadType, .plateLoaded)
        XCTAssertEqual(store.previousSetLogsBySetNumber(for: exercise, setNumbers: [1])[1]?.weight, 50)
        store.setMachineLoadType(for: exercise.id, type: nil)
        let cleared = try XCTUnwrap(store.workout?.exercises.first)
        XCTAssertNil(cleared.machineLoadType)
        XCTAssertTrue(store.previousSetLogsBySetNumber(for: cleared, setNumbers: [1]).isEmpty)
        XCTAssertEqual(store.setLogs(for: cleared), originalSets)
        for (index, setup) in MachineLoadType.allCases.enumerated() {
            store.setMachineLoadType(for: exercise.id, type: setup)
            let updated = try XCTUnwrap(store.workout?.exercises.first)
            XCTAssertEqual(updated.machineLoadType, setup)
            XCTAssertEqual(store.displayState.exercises.first?.machineLoadType, setup)
            XCTAssertEqual(store.previousSetLogsBySetNumber(for: updated, setNumbers: [1])[1]?.weight, Double(50 + index * 10))
            XCTAssertEqual(store.setLogs(for: updated), originalSets)
        }
        XCTAssertEqual(repository.completedWorkouts, history)
        repository.persistWorkoutSnapshot()
        let saved = store.finish(effort: 3, notes: "")
        XCTAssertEqual(saved?.exercises.first?.machineLoadType, .other)
        XCTAssertEqual(saved?.sets.first { $0.id == log.id }?.weight, 75)
    }

    @MainActor
    func testPreviousSetsExcludeFutureAndCurrentWorkoutAndRefreshWhenBackdatedDayChanges() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let calendar = Calendar.current
        let firstDay = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: now))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: firstDay))
        let store = ActiveWorkoutStore(repository: repository, now: { now })
        let active = try XCTUnwrap(store.startFreestyle(gymID: nil, bodyweight: nil, unit: .kilograms, historyDate: firstDay))
        let press = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })
        store.addExercises([press])
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        store.setMachineLoadType(for: exercise.id, type: .plateLoaded)
        let loaded = try XCTUnwrap(store.workout?.exercises.first)
        var currentSet = try XCTUnwrap(store.setLogs(for: loaded).first)
        currentSet.weight = 75
        currentSet.reps = 8
        store.updateSet(currentSet)
        let originalSets = store.setLogs(for: loaded)

        func record(offset: TimeInterval, weight: Double) -> CompletedWorkout {
            var result = makeExerciseHistoryWorkout(completedAt: firstDay.addingTimeInterval(offset), unit: .kilograms,
                                                    sets: [(weight, 8, false, true)])
            result.sourcePlanID = UUID()
            result.exercises[0].exerciseID = press.id
            result.exercises[0].machineLoadType = .plateLoaded
            return result
        }
        let prior = record(offset: -60, weight: 100)
        let equal = record(offset: 0, weight: 120)
        let later = record(offset: 60, weight: 130)
        var current = record(offset: -1, weight: 180)
        current.id = active.id
        current.sets[0].workoutID = active.id
        repository.completedWorkouts = [later, equal, current, prior]
        XCTAssertEqual(store.previousSetLogsBySetNumber(for: loaded, setNumbers: [1])[1]?.id, prior.sets[0].id)

        var draft = try XCTUnwrap(repository.activeWorkout)
        draft.historyDate = calendar.startOfDay(for: nextDay)
        repository.activeWorkout = draft
        XCTAssertEqual(store.previousSetLogsBySetNumber(for: loaded, setNumbers: [1])[1]?.id, later.sets[0].id)
        XCTAssertEqual(store.setLogs(for: loaded), originalSets)
    }

    @MainActor
    func testMachineSetupCarriesOnlyFromEarlierWorkingSetsInSamePlanAndClearSurvivesReload() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let calendar = Calendar.current
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let cutoff = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: now))
        let programStore = ProgramStore(repository: repository)
        let plan = try XCTUnwrap(programStore.createPlan(name: "Machine training"))
        let week = try XCTUnwrap(programStore.weeks(planID: plan.id).first)
        let session = programStore.addSession(to: week, day: "Tuesday", name: "Legs")
        let press = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })
        programStore.addExercises([press], to: session)

        func prior(at offset: TimeInterval, setup: MachineLoadType, planID: UUID?, warmup: Bool = false) -> CompletedWorkout {
            var history = makeExerciseHistoryWorkout(
                completedAt: cutoff.addingTimeInterval(offset), unit: .kilograms, sets: [(80, 8, warmup, true)]
            )
            history.sourcePlanID = planID
            history.exercises[0].exerciseID = press.id
            history.exercises[0].machineLoadType = setup
            return history
        }
        let usable = prior(at: -300, setup: .plateLoaded, planID: plan.id)
        repository.completedWorkouts = [
            prior(at: 60, setup: .stackLoaded, planID: plan.id),
            prior(at: 0, setup: .stackLoaded, planID: plan.id),
            prior(at: -60, setup: .stackLoaded, planID: nil),
            prior(at: -120, setup: .other, planID: UUID()),
            prior(at: -180, setup: .other, planID: plan.id, warmup: true),
            usable
        ]
        let store = ActiveWorkoutStore(repository: repository, now: { now })
        let active = try XCTUnwrap(store.startPlanned(session: session, planID: plan.id, gymID: nil,
                                                      bodyweight: nil, unit: .kilograms, historyDate: cutoff))
        let exercise = try XCTUnwrap(active.exercises.first)
        XCTAssertEqual(exercise.machineLoadType, .plateLoaded)
        XCTAssertEqual(store.lastRecordedMachineSetup(for: press.id)?.date, usable.completedAt)

        store.setMachineLoadType(for: exercise.id, type: nil)
        repository.persistWorkoutSnapshot()
        let restored = DemoRepository(workoutPersistenceStore: persistence)
        let restoredStore = ActiveWorkoutStore(repository: restored, now: { now.addingTimeInterval(1_800) })
        let reopened = try XCTUnwrap(restoredStore.workout?.exercises.first)
        XCTAssertEqual(reopened.id, exercise.id)
        XCTAssertNil(reopened.machineLoadType)
        var log = try XCTUnwrap(restoredStore.setLogs(for: reopened).first)
        log.weight = 80
        log.reps = 8
        log.isComplete = true
        restoredStore.updateSet(log)
        let completed = try XCTUnwrap(restoredStore.finish(effort: 3, notes: ""))
        let repeated = try XCTUnwrap(restoredStore.repeatWorkout(completed, gymID: nil, bodyweight: nil, unit: .kilograms))
        XCTAssertNil(repeated.exercises.first?.machineLoadType)
    }

    @MainActor
    func testSubstitutionKeepsCompletedSetsAndUsesTheReplacementMachineSetup() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let press = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "leg_press" })
        let row = try XCTUnwrap(MockData.trainingExerciseLibrary.first { $0.id == "seated_cable_row" })
        let now = Date.now
        var history = makeExerciseHistoryWorkout(completedAt: now.addingTimeInterval(-600), unit: .kilograms,
                                                 sets: [(70, 8, false, true)])
        history.exercises[0].exerciseID = row.id
        history.exercises[0].machineLoadType = .other
        repository.completedWorkouts = [history]
        let store = ActiveWorkoutStore(repository: repository, now: { now })
        _ = try XCTUnwrap(store.startFreestyle(gymID: nil, bodyweight: nil, unit: .kilograms))
        store.addExercises([press])
        let exercise = try XCTUnwrap(store.workout?.exercises.first)
        XCTAssertNil(exercise.machineLoadType)
        store.setMachineLoadType(for: exercise.id, type: .plateLoaded)
        let logs = store.setLogs(for: exercise)
        var completed = try XCTUnwrap(logs.first)
        completed.weight = 90
        completed.reps = 8
        completed.isComplete = true
        store.updateSet(completed)
        let originalCompleted = try XCTUnwrap(store.setLogs(for: exercise).first { $0.id == completed.id })
        var unfinished = try XCTUnwrap(logs.dropFirst().first)
        unfinished.weight = 95
        unfinished.reps = 7
        unfinished.rpe = 9
        store.updateSet(unfinished)

        let replacement = try XCTUnwrap(store.substituteExercise(exercise, with: row))
        XCTAssertNotEqual(replacement.id, exercise.id)
        XCTAssertEqual(replacement.machineLoadType, .other)
        XCTAssertEqual(store.workout?.exercises.first { $0.id == exercise.id }?.machineLoadType, .plateLoaded)
        XCTAssertEqual(store.setLogs(for: exercise).first { $0.id == completed.id }, originalCompleted)
        XCTAssertFalse(repository.workoutSetLogs.contains { $0.id == unfinished.id })
        let replacementSets = store.setLogs(for: replacement)
        XCTAssertEqual(replacementSets.count, logs.count - 1)
        XCTAssertTrue(replacementSets.allSatisfy { !$0.isComplete && $0.weight == nil && $0.reps == nil && $0.rpe == nil })
    }

    @MainActor
    func testSetupFilterSeparatesSetsWithinWorkoutAndPreservesRecordLinks() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var workout = makeExerciseHistoryWorkout(
            completedAt: .now, unit: .kilograms, sets: [(80, 5, false, true)]
        )
        workout.exercises[0].machineLoadType = .plateLoaded
        for (setup, weight) in [(MachineLoadType.stackLoaded, 100.0), (.other, 120.0)] {
            var exercise = workout.exercises[0]
            exercise.id = UUID()
            exercise.machineLoadType = setup
            workout.exercises.append(exercise)
            var set = workout.sets[0]
            set.id = UUID()
            set.prescriptionID = exercise.id
            set.weight = weight
            workout.sets.append(set)
        }
        var unknown = makeExerciseHistoryWorkout(
            completedAt: Date().addingTimeInterval(-86_400), unit: .kilograms,
            sets: [(150, 5, false, true)]
        )
        unknown.exercises[0].machineLoadType = nil
        repository.completedWorkouts = [workout, unknown]
        let store = TrainingProgressStore(repository: repository)
        for (filter, expectedWeight, expectedID) in [
            (ExerciseHistorySetupFilter.setup(.plateLoaded), 80.0, workout.id),
            (.setup(.stackLoaded), 100.0, workout.id),
            (.setup(.other), 120.0, workout.id),
            (.setup(nil), 150.0, unknown.id),
            (.setup(.plateLoaded), 80.0, workout.id)
        ] {
            let history = store.exerciseHistory(for: "barbell_bench_press", setupFilter: filter)
            XCTAssertEqual(history.count, 1)
            XCTAssertEqual(history.first?.sets.count, 1)
            XCTAssertEqual(try XCTUnwrap(history.first?.sessionVolumeKilograms), expectedWeight * 5, accuracy: 0.001)
            let records = store.exerciseRecords(for: "barbell_bench_press", setupFilter: filter)
            XCTAssertEqual(records.heaviestWeightKilograms, expectedWeight)
            XCTAssertEqual(records.estimatedMaxWorkoutID, expectedID)
            XCTAssertEqual(records.sessionVolumeWorkoutID, expectedID)
            XCTAssertEqual(records.setVolumeWorkoutID, expectedID)
            XCTAssertEqual(records.heaviestWeightWorkoutID, expectedID)
        }
        XCTAssertEqual(store.exerciseHistory(for: "barbell_bench_press").flatMap(\.sets).count, 4)
        XCTAssertEqual(store.exerciseRecords(for: "barbell_bench_press").heaviestWeightKilograms, 150)
        XCTAssertEqual(repository.completedWorkouts, [workout, unknown])
    }

    @MainActor
    func testRepeatCopiesLoggedStructureAndConvertsEveryRecordedUnit() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var original = makeExerciseHistoryWorkout(completedAt: .now, unit: .pounds,
            sets: [(45, 10, true, true), (135, 5, false, true), (225, 3, false, true),
                   (245, 1, false, true), (275, 1, false, true), (315, 1, false, false)])
        original.exercises[0].targetSets = 3
        original.exercises[0].machineLoadType = .plateLoaded
        original.sets[2].recordedUnit = .kilograms
        original.sets[2].weight = 100
        var second = makeExerciseHistoryWorkout(completedAt: .now, unit: .pounds,
            sets: [(90, 12, false, true), (180, 8, false, true)])
        second.exercises[0].targetSets = 3
        second.exercises[0].exerciseID = "machine_iso_lateral_shoulder_press"
        second.exercises[0].order = 1
        original.exercises.append(second.exercises[0])
        original.sets += second.sets.map { log in
            var copy = log
            copy.workoutID = original.id
            return copy
        }
        let plansBefore = repository.workoutPrescriptions
        let store = ActiveWorkoutStore(repository: repository)
        let repeated = try XCTUnwrap(store.repeatWorkout(original, gymID: nil, bodyweight: nil, unit: .kilograms))
        XCTAssertEqual(repeated.exercises.map(\.targetSets), [3, 3], "Plan references stay separate from copied rows")
        XCTAssertEqual(store.setLogs(for: repeated.exercises[0]).count, 5)
        XCTAssertEqual(store.setLogs(for: repeated.exercises[1]).count, 2)
        XCTAssertEqual(repeated.exercises[0].machineLoadType, .plateLoaded)
        for (oldExercise, newExercise) in zip(original.exercises, repeated.exercises) {
            let expected = original.sets.filter { $0.prescriptionID == oldExercise.id && $0.isComplete }.sorted { $0.setNumber < $1.setNumber }
            for (old, new) in zip(expected, store.setLogs(for: newExercise)) {
                XCTAssertEqual(try XCTUnwrap(new.weight), MeasurementFormatting.convert(try XCTUnwrap(old.weight), from: old.recordedUnit, to: .kilograms), accuracy: 0.001)
                XCTAssertEqual(new.reps, old.reps)
                XCTAssertEqual(new.isWarmup, old.isWarmup)
                XCTAssertFalse(new.isComplete)
                XCTAssertNil(new.rpe)
                XCTAssertNotEqual(new.id, old.id)
            }
        }
        XCTAssertEqual(repository.workoutPrescriptions, plansBefore)
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
    }

    @MainActor
    func testPlanProgressSeparatesMissingTargetsFromExtraSets() throws {
        let first = WorkoutExercisePrescription(
            id: UUID(), sessionID: UUID(), exerciseID: "bench", exerciseName: "Bench",
            bodyPart: "Chest", equipment: "Barbell", sets: 3, reps: "5", restSeconds: 120, order: 0, notes: ""
        )
        var second = first
        second.id = UUID()
        second.exerciseName = "Shoulder Press"
        var bench = makeExerciseHistoryWorkout(completedAt: .now, unit: .pounds,
            sets: [(100, 5, false, true), (100, 5, false, true), (100, 5, false, true), (100, 5, false, true)])
        bench.exercises[0].sourcePrescriptionID = first.id
        var shoulder = makeExerciseHistoryWorkout(completedAt: .now, unit: .pounds,
            sets: [(100, 5, false, true), (100, 5, false, true)])
        shoulder.exercises[0].sourcePrescriptionID = second.id
        let progress = WorkoutPlanProgress(prescriptions: [first, second], exercises: bench.exercises + shoulder.exercises, sets: bench.sets + shoulder.sets)
        XCTAssertEqual(progress.plannedSets, 6)
        XCTAssertEqual(progress.matchedSets, 5)
        XCTAssertEqual(progress.extraSets, 1)
        XCTAssertFalse(progress.isComplete)
        XCTAssertEqual(progress.unmetTargets, ["Shoulder Press: 2/3 sets"])
    }

    func testFinishEstimateGainForUnrankedExerciseRequiresPriorBest() {
        var old = makeCompletedWorkout(completedAt: .now)
        old.exercises[0].exerciseID = "custom_curl"
        old.exercises[0].rankingExerciseID = nil
        old.exercises[0].trackingType = "Weight + Reps"
        var current = old
        current.id = UUID()
        func gains() -> [WorkoutPRDetector.EstimateGain] {
            WorkoutPRDetector.estimateGains(exercises: current.exercises, sets: current.sets,
                history: [old], excluding: current.id, catalog: [])
        }
        XCTAssertTrue(gains().isEmpty)
        current.sets[0].weight = 200
        XCTAssertTrue(gains().isEmpty)
        current.sets[0].weight = 230
        XCTAssertEqual(gains().count, 1)
        current.sets[0].isWarmup = true
        XCTAssertTrue(gains().isEmpty)
    }

    func testWorkoutComparisonExplainsSetupAndExerciseChanges() {
        let previous = makeExerciseHistoryWorkout(completedAt: .now, unit: .kilograms, sets: [(100, 5, false, true)])
        var current = makeExerciseHistoryWorkout(completedAt: .now, unit: .pounds, sets: [(220.462, 5, false, true)])
        var comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: previous, catalog: [])
        XCTAssertEqual(comparison.matchedCount, 1)
        XCTAssertEqual(comparison.entries.first?.currentVolumeKilograms ?? 0, comparison.entries.first?.previousVolumeKilograms ?? 1, accuracy: 0.01)
        current.exercises[0].exerciseID = "substitute"
        comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: previous, catalog: [])
        XCTAssertEqual(comparison.matchedCount, 0)
        XCTAssertTrue(comparison.entries[0].exclusionReason?.contains("Added or substituted") == true)
        XCTAssertEqual(comparison.added, [current.exercises[0].exerciseName])
        XCTAssertEqual(comparison.omitted, [previous.exercises[0].exerciseName])
        XCTAssertEqual(comparison.previousOnly.count, 1)

        var machinePrevious = previous
        machinePrevious.exercises[0].equipment = "Machine"
        machinePrevious.exercises[0].machineLoadType = .plateLoaded
        current.exercises[0].exerciseID = previous.exercises[0].exerciseID
        current.exercises[0].equipment = "Machine"
        current.exercises[0].machineLoadType = nil
        comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: machinePrevious, catalog: [])
        XCTAssertEqual(comparison.matchedCount, 0)
        XCTAssertTrue(comparison.entries[0].exclusionReason?.contains("not specific enough") == true)
        current.exercises[0].machineLoadType = .stackLoaded
        comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: machinePrevious, catalog: [])
        XCTAssertTrue(comparison.entries[0].exclusionReason?.contains("different or unrecorded") == true)
        current.exercises[0].machineLoadType = .plateLoaded
        comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: machinePrevious, catalog: [])
        XCTAssertEqual(comparison.matchedCount, 1)
        current.exercises[0].trackingType = "Time"
        comparison = WorkoutComparison(exercises: current.exercises, sets: current.sets, previous: machinePrevious, catalog: [])
        XCTAssertEqual(comparison.matchedCount, 0)
    }

    @MainActor
    func testMachineSuggestionSkipsUnknownAndUnloggedSetups() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        var known = makeExerciseHistoryWorkout(completedAt: Date(timeIntervalSince1970: 100), unit: .pounds, sets: [(100, 5, false, true)])
        known.exercises[0].machineLoadType = .plateLoaded
        let unknown = makeExerciseHistoryWorkout(completedAt: Date(timeIntervalSince1970: 200), unit: .pounds, sets: [(100, 5, false, true)])
        var unfinished = makeExerciseHistoryWorkout(completedAt: Date(timeIntervalSince1970: 300), unit: .pounds, sets: [(100, 5, false, false)])
        unfinished.exercises[0].machineLoadType = .stackLoaded
        repository.completedWorkouts = [unknown, unfinished, known]
        let suggestion = TrainingProgressStore(repository: repository).exerciseHistory(for: "barbell_bench_press")
        XCTAssertEqual(suggestion.count, 2)
        let store = ActiveWorkoutStore(repository: repository)
        _ = try XCTUnwrap(store.startFreestyle(gymID: nil, bodyweight: nil, unit: .pounds))
        let result = store.lastRecordedMachineSetup(for: "barbell_bench_press")
        XCTAssertEqual(result?.type, .plateLoaded)
        XCTAssertEqual(result?.date, known.completedAt)
        XCTAssertNil(repository.completedWorkouts[0].exercises[0].machineLoadType)
    }

    private func makeExerciseHistoryWorkout(
        completedAt: Date,
        unit: UnitSystem,
        sets values: [(weight: Double, reps: Int, warmup: Bool, complete: Bool)]
    ) -> CompletedWorkout {
        let workoutID = UUID()
        let prescriptionID = UUID()
        let exercise = WorkoutExerciseSnapshot(
            id: prescriptionID,
            sourcePrescriptionID: nil,
            exerciseID: "barbell_bench_press",
            exerciseName: "Barbell Bench Press",
            bodyPart: "Chest",
            equipment: "Barbell",
            targetSets: values.count,
            targetReps: "5",
            restSeconds: 120,
            order: 0,
            notes: "",
            rankingExerciseID: "bench"
        )
        let sets = values.enumerated().map { index, value in
            WorkoutSetLog(
                id: UUID(),
                prescriptionID: prescriptionID,
                performedAt: completedAt,
                setNumber: index + 1,
                weight: value.weight,
                reps: value.reps,
                rpe: 8,
                isWarmup: value.warmup,
                isComplete: value.complete,
                workoutID: workoutID,
                recordedUnit: unit
            )
        }
        return CompletedWorkout(
            id: workoutID,
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "History Test",
            dayLabel: "Test Day",
            startedAt: completedAt.addingTimeInterval(-1_800),
            completedAt: completedAt,
            duration: 1_800,
            effort: 3,
            notes: "",
            gymID: nil,
            bodyweight: nil,
            unit: unit,
            exercises: [exercise],
            sets: sets,
            linkedSubmissionIDs: []
        )
    }




}
