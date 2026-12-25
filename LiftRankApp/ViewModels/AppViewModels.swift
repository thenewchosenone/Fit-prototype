import Foundation
import Combine
import Network
import os
import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppState: ObservableObject {
    static let maximumJoinedGyms = 3
    static let emailConfirmationSuccessMessage = "Email confirmed. Sign in with your email and password to continue."
    static let emailConfirmationSetupMessage = "Your email is confirmed, but we couldn't finish opening your account. Sign in to continue."
    private static let launchLog = OSLog(subsystem: "com.liftrank.app", category: "Launch")
#if DEBUG
    private func seedWorkoutCelebrationFixture(withRecords: Bool) {
        guard let bench = trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }),
              let press = trainingExerciseLibrary.first(where: { $0.id == "barbell_overhead_press" }) else { return }
        repository.discardActiveWorkout()
        repository.completedWorkouts = []
        repository.lifts.removeAll { $0.userID == repository.currentProfile.id }
        repository.achievementUnlocks = []
        let now = Date.now

        func seedWorkout(at startedAt: Date, exercises: [TrainingExerciseCatalogItem],
                         sets: [(exerciseID: String, weight: Double, reps: Int)]) {
            guard let workout = repository.startFreestyleWorkout(
                name: "Upper Strength", gymID: nil, bodyweight: currentProfile.bodyweightPounds,
                unit: .pounds, historyDate: nil, at: startedAt
            ) else { return }
            repository.addExercisesToActiveWorkout(exercises)
            for (exerciseID, weight, reps) in sets {
                guard let exercise = repository.activeWorkout?.exercises.first(where: { $0.exerciseID == exerciseID }),
                      var log = repository.workoutSetLogs.first(where: {
                          $0.workoutID == workout.id && $0.prescriptionID == exercise.id && !$0.isComplete
                      }) else { continue }
                log.weight = weight
                log.reps = reps
                repository.updateWorkoutSetLog(log)
                _ = repository.applyWorkoutSetCompletion(logID: log.id, isComplete: true, source: .manual)
            }
        }

        for offset in 0..<(withRecords ? 1 : 3) {
            let completedAt = now.addingTimeInterval(-3_600 - Double(offset) * 120)
            let duration: TimeInterval = withRecords ? 1_200 : 60
            seedWorkout(at: completedAt.addingTimeInterval(-duration), exercises: [bench], sets: [(bench.id, 100, 5)])
            _ = repository.finishActiveWorkout(effort: 0, notes: "", at: completedAt)
        }
        seedWorkout(
            at: now.addingTimeInterval(withRecords ? -2_400 : -180),
            exercises: withRecords ? [bench, press] : [bench],
            sets: withRecords ? [(bench.id, 225, 1), (bench.id, 205, 5), (press.id, 80, 8)] : [(bench.id, 100, 5)]
        )
    }

    private static let uiTestGymFixture = Gym(
        id: UUID(uuidString: "C0000000-0000-0000-0000-000000000063")!,
        name: "Crunch Fitness - South Beach",
        city: "Miami Beach",
        state: "Florida",
        memberCount: 0,
        verifiedLiftCount: 0
    )
    private static let uiTestDubaiGym = Gym(
        id: UUID(uuidString: "D0000000-0000-0000-0000-000000000101")!,
        name: "GymNation - Bur Dubai", city: "Dubai", state: "Dubai",
        memberCount: 0, verifiedLiftCount: 0, countryCode: "AE"
    )
    private static let uiTestSearchGymFixture = Gym(
        id: UUID(uuidString: "C0000000-0000-0000-0000-000000000064")!,
        name: "Crunch Fitness - Cutler Bay",
        city: "Cutler Bay",
        state: "Florida",
        memberCount: 0,
        verifiedLiftCount: 0
    )
#endif
    let profilePhotoStore: ProfilePhotoStore = LocalProfilePhotoStore.shared
    let repository: DemoRepository
    @Published var workoutReminderError: String?
    @Published private(set) var notificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published var pushRegistrationError: String?
    @Published var workoutCompletionError: String?
    @Published private(set) var isLoadingInitialTrainingData = false
    @Published var notificationNavigationMessage: String?
    @Published var notificationDestinationLoading = false
    @Published var friendActivityShareError: String?
    @Published var pendingBodyweightRefreshOwnerID: UUID?
    @Published var selectedWorkoutPlanID = MockData.defaultWorkoutPlanID
    @Published var showingPasswordUpdate = false
    @Published private(set) var remotePresentationGeneration = UUID()
    @Published private(set) var remotePresentationError: String?
    @Published private var remotePresentationViewerID: UUID?
    private var isRemotePresentationActive = false
    private var isTrackingRemotePresentation = false
    private var remotePresentationCheck: Task<Void, Never>?
    private var pendingBlockChanges = 0
    private var cancellables = Set<AnyCancellable>()
    private let friendActivityNetworkMonitor = NWPathMonitor()
    private var friendActivityWasConnected: Bool?
    var profilePhotoMutation = 0
    var profilePhotoDownloadsInFlight = Set<String>()
    var bodyweightHistoryRequestID: UUID?
    let router: AppRouter
    let sessionStore: SessionStore
    let profileStore: ProfileStore
    let accountSocialStore: AccountSocialStore
    let activeWorkoutStore: ActiveWorkoutStore
    let workoutPRSubmissionStore: WorkoutPRSubmissionStore
    let programStore: ProgramStore
    let workoutSyncStore: WorkoutSyncStore
    let trainingProgressStore: TrainingProgressStore
    let exerciseLibraryStore: ExerciseLibraryStore
    let competitionStore: CompetitionStore
    let notificationStore: NotificationStore
    let analyticsStore: AnalyticsStore
    let forumStore: ForumStore
    let features: FeatureAvailability
    private var cachedCompetitiveStatistics: CompetitiveStatistics?
    private var cachedCompetitiveStatisticsSignature: CompetitiveStatisticsSignature?
    private var forwardedObjectWillChangeTask: Task<Void, Never>?
    private var postAuthenticationRefreshTask: Task<Void, Never>?
    private var notificationDestinationTask: Task<Void, Never>?
    private var pendingForumNotification: (post: ForumPost, isCurrent: @MainActor () -> Bool)?
    private let launchSignpostID: OSSignpostID
    private var didRecordLaunchReady = false

    private let launchServiceContainer: AppServiceContainer
    private(set) var serviceContainer: AppServiceContainer!

    private(set) var accountStatus: AccountStatus {
        get { sessionStore.status }
        set { sessionStore.transition(to: newValue) }
    }

    private(set) var accountSession: AccountSession? {
        get { sessionStore.session }
        set { sessionStore.updateSession(newValue) }
    }

    var accountOperationInProgress: Bool { sessionStore.isOperationInProgress }

    var pendingAppleFullName: String? { AppleIdentityStore.pendingFullName }
    var hasAppleAuthorization: Bool { AppleIdentityStore.hasStoredCredential }

    var accountMessage: String? {
        get { sessionStore.message }
        set { sessionStore.message = newValue }
    }

    private(set) var outstandingLegalDocuments: [LegalDocument] {
        get { sessionStore.outstandingLegalDocuments }
        set { sessionStore.updateOutstandingLegalDocuments(newValue) }
    }

    private(set) var authenticatedPrivacy: ProfilePrivacySettings {
        get { sessionStore.privacy }
        set { sessionStore.updatePrivacy(newValue) }
    }

    init(repository: DemoRepository? = nil, serviceContainer: AppServiceContainer? = nil) {
        let launchSignpostID = OSSignpostID(log: Self.launchLog)
        os_signpost(.begin, log: Self.launchLog, name: "LiftRank launch", signpostID: launchSignpostID)
        self.launchSignpostID = launchSignpostID
        let resolvedRepository = repository ?? DemoRepository()
        let resolvedServiceContainer = serviceContainer ?? AppServiceContainer.make(repository: resolvedRepository)
        self.launchServiceContainer = resolvedServiceContainer
        self.features = resolvedServiceContainer.features
        self.repository = resolvedRepository
        self.router = AppRouter()
        self.sessionStore = SessionStore(
            authenticationService: resolvedServiceContainer.authentication,
            legalAcceptanceService: resolvedServiceContainer.legalAcceptances,
            accountDeletionService: resolvedServiceContainer.accountDeletion
        )
        let resolvedProfileStore = ProfileStore(
            repository: resolvedRepository,
            profileService: resolvedServiceContainer.profile
        )
        self.profileStore = resolvedProfileStore
        self.accountSocialStore = AccountSocialStore(
            repository: resolvedRepository,
            profileStore: resolvedProfileStore,
            gymService: resolvedServiceContainer.gyms,
            gymMembershipService: resolvedServiceContainer.gymMemberships,
            profileService: resolvedServiceContainer.profile,
            socialService: resolvedServiceContainer.social
        )
        self.activeWorkoutStore = ActiveWorkoutStore(repository: resolvedRepository)
        self.programStore = ProgramStore(repository: resolvedRepository)
        self.workoutSyncStore = WorkoutSyncStore(
            repository: resolvedRepository,
            service: resolvedServiceContainer.workoutSync
        )
        self.trainingProgressStore = TrainingProgressStore(repository: resolvedRepository)
        self.exerciseLibraryStore = ExerciseLibraryStore(repository: resolvedRepository)
        let resolvedCompetitionStore = CompetitionStore(
            repository: resolvedRepository,
            liftService: resolvedServiceContainer.lifts,
            leaderboardService: resolvedServiceContainer.leaderboards,
            verificationService: resolvedServiceContainer.verification,
            mediaUploadService: resolvedServiceContainer.media,
            analyticsService: resolvedServiceContainer.analytics,
            prepareForPRSharing: workoutSyncStore.prepareForPRSharing(workoutID:ownerID:)
        )
        self.competitionStore = resolvedCompetitionStore
        self.workoutPRSubmissionStore = WorkoutPRSubmissionStore(
            repository: resolvedRepository,
            liftSubmitter: resolvedCompetitionStore,
            exercise: { exerciseID in
                MockData.exercises.first { $0.id == exerciseID }
            }
        )
        self.notificationStore = NotificationStore(
            repository: resolvedRepository,
            notificationService: resolvedServiceContainer.notifications
        )
        self.analyticsStore = AnalyticsStore(service: resolvedServiceContainer.analytics)
        self.forumStore = ForumStore(service: resolvedServiceContainer.forum)
        self.serviceContainer = resolvedServiceContainer
        self.exerciseLibraryStore.prewarmBundledExercises()
        self.repository.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        self.competitionStore.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        self.sessionStore.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        self.sessionStore.$session
            .map { $0?.userID }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.isTrackingRemotePresentation else { return }
                self.invalidateRemotePresentation()
                Task { await self.verifyRemotePresentation() }
            }
            .store(in: &cancellables)
        self.accountSocialStore.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        self.accountSocialStore.$blocks
            .map { Set($0.map(\.blockedID)) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.isTrackingRemotePresentation, !self.isDemoMode else { return }
                self.invalidateRemotePresentation()
                Task { await self.verifyRemotePresentation() }
            }
            .store(in: &cancellables)
        self.notificationStore.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        self.workoutSyncStore.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleForwardedObjectWillChange()
            }
            .store(in: &cancellables)
        friendActivityNetworkMonitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasConnected = self.friendActivityWasConnected
                self.friendActivityWasConnected = connected
                if wasConnected == false && connected {
                    if let ownerID = self.pendingBodyweightRefreshOwnerID {
                        await self.retryPendingBodyweightRefresh(for: ownerID)
                    }
                    if !self.repository.pendingFriendActivityShares.isEmpty {
                        await self.retryFriendActivityShares()
                    }
                }
            }
        }
        friendActivityNetworkMonitor.start(queue: DispatchQueue(label: "com.liftrank.friend-activity-network"))
    }

    deinit {
        friendActivityNetworkMonitor.cancel()
    }

    func recordLaunchReadyIfNeeded() {
        guard !didRecordLaunchReady,
              accountStatus == .authenticated || accountStatus == .demo || accountStatus == .guest else { return }
        didRecordLaunchReady = true
        os_signpost(.end, log: Self.launchLog, name: "LiftRank launch", signpostID: launchSignpostID)
    }

    var leaderboardFocusRequestID: UUID? {
        get { competitionStore.focusRequestID }
        set { competitionStore.focusRequestID = newValue }
    }

    var leaderboardFilters: LeaderboardFilters {
        get { competitionStore.filters }
        set { competitionStore.filters = newValue }
    }

    var verifiedOnly: Bool {
        get { competitionStore.verifiedOnly }
        set { competitionStore.verifiedOnly = newValue }
    }

    private func scheduleForwardedObjectWillChange() {
        guard forwardedObjectWillChangeTask == nil else { return }
        forwardedObjectWillChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard let self, !Task.isCancelled else { return }
            self.forwardedObjectWillChangeTask = nil
            self.objectWillChange.send()
        }
    }

    var uploadProgress: Double {
        get { competitionStore.uploadProgress }
        set { competitionStore.uploadProgress = newValue }
    }

    func refreshAchievementUnlocks() {
        repository.refreshAchievementUnlocks()
    }

    var lastSubmissionResult: LiftSubmission? {
        get { competitionStore.lastSubmissionResult }
        set { competitionStore.lastSubmissionResult = newValue }
    }

    var isDemoMode: Bool { sessionStore.isDemoMode }
    var isGuestMode: Bool { sessionStore.isGuestMode }
    var isAuthenticated: Bool { sessionStore.isAuthenticated }

    static var allowsDemoMode: Bool {
#if DEBUG
        true
#else
        false
#endif
    }

    func restoreAccount() async {
        switch accountStatus {
        case .restoring: break
        case .failure: accountStatus = .restoring
        default: return
        }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-removePersonalWorkoutDemoHistory") {
            repository.removePersonalWorkoutDemoHistory()
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestingAuthentication") {
            installServiceContainer(.demo(repository: repository))
            accountStatus = .signedOut
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestingRestoredAuthenticatedAccount") {
            installServiceContainer(.demo(repository: repository))
            var profile = MockData.demoProfile
            profile.username = "restored_lifter"
            profile.displayName = "Restored Lifter"
            repository.currentProfile = profile
            repository.profiles = [profile]
            profileStore.saveProfile(profile)
            activeWorkoutStore.synchronizeAccountScope()
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestingAuthenticatedAccount") {
            installServiceContainer(.demo(repository: repository))
            var profile = MockData.demoProfile
            profile.username = "deletion_test"
            profile.displayName = "Deletion Test"
            repository.currentProfile = profile
            repository.profiles = [profile]
            profileStore.saveProfile(profile)
            activeWorkoutStore.synchronizeAccountScope()
            accountSession = AccountSession(
                userID: profile.id,
                email: "deletion@example.test",
                expiresAt: .now.addingTimeInterval(3_600)
            )
            accountStatus = .authenticated
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestingOnboarding") {
            installServiceContainer(.demo(repository: repository))
            var profile = MockData.demoProfile
            profile.trainingFocus = nil
            profile.yearsExperience = 0
            repository.currentProfile = profile
            profileStore.saveProfile(profile)
            accountSocialStore.clear()
            if ProcessInfo.processInfo.arguments.contains("-uiTestingCompetitionFixture") {
                repository.seedDemoLeaderboardDataIfNeeded()
                repository.gyms.append(Self.uiTestDubaiGym)
            }
            activeWorkoutStore.synchronizeAccountScope()
            accountSession = AccountSession(
                userID: profile.id,
                email: "onboarding@example.test",
                expiresAt: .now.addingTimeInterval(3_600)
            )
            accountStatus = .needsOnboarding
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestingDemoMode") {
            await enterDemoMode()
            if ProcessInfo.processInfo.arguments.contains("-uiTestingMe") {
                router.selectedTab = .profile
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingEmptyRecentPRs") {
                repository.lifts.removeAll { $0.userID == repository.currentProfile.id }
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingGymFixture") {
                let gym = Self.uiTestGymFixture
                repository.gyms = [gym, Self.uiTestSearchGymFixture, Self.uiTestDubaiGym]
                repository.joinedGymIDs = [gym.id]
                repository.currentProfile.primaryGymID = gym.id
                repository.currentProfile.primaryGymName = gym.name
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingCompetitionFixture") {
                let gym = Self.uiTestGymFixture
                var athlete = MockData.demoProfile
                athlete.id = UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!
                athlete.username = "marcus_reed"
                athlete.displayName = "Marcus Reed"
                athlete.bodyweightPounds = 180
                athlete.city = gym.city
                athlete.state = gym.state
                athlete.primaryGymID = gym.id
                athlete.primaryGymName = gym.name
                repository.profiles = [athlete, repository.currentProfile]
                if let social = serviceContainer.social as? MockSocialService {
                    social.friendshipRequests = ProcessInfo.processInfo.arguments.contains("-uiTestingIncomingFriendRequest")
                        ? [FriendRequest(id: UUID(), userID: athlete.id, displayName: athlete.displayName,
                                         isIncoming: true, isAccepted: false)] : []
                }
                repository.gyms = [gym, Self.uiTestSearchGymFixture]
                let athleteLift = LiftSubmission(
                    id: UUID(uuidString: "A0000000-0000-0000-0000-000000000002")!,
                    userID: athlete.id,
                    exerciseID: "bench",
                    exerciseName: "Barbell bench press",
                    weight: 315,
                    unit: .pounds,
                    normalizedWeightKilograms: RankingCalculator.poundsToKilograms(315),
                    repetitions: 1,
                    isActualOneRepMax: true,
                    estimatedOneRepMax: 315,
                    bodyweightAtLift: 180,
                    bodyweightMultiple: 1.75,
                    equipmentType: .raw,
                    variation: "Competition",
                    gymID: gym.id,
                    performedAt: .now,
                    remoteVideoURL: URL(string: "https://example.test/lift-video.mp4"),
                    caption: "Focused launch fixture",
                    verificationStatus: .videoVerified,
                    visibility: .publicLift,
                    createdAt: .now,
                    updatedAt: .now,
                    competitiveMovement: .barbellBenchPress,
                    evidenceStatus: .videoBacked,
                    moderationStatus: .clear
                )
                var currentUserLift = athleteLift
                currentUserLift.id = UUID(uuidString: "A0000000-0000-0000-0000-000000000003")!
                currentUserLift.userID = repository.currentProfile.id
                currentUserLift.caption = "Current athlete media fixture"
                repository.lifts = [athleteLift, currentUserLift]
                if ProcessInfo.processInfo.arguments.contains("-uiTestingComparisonFixture") {
                    repository.lifts[1].weight = 205
                    repository.lifts[1].normalizedWeightKilograms = RankingCalculator.poundsToKilograms(205)
                    repository.lifts[1].estimatedOneRepMax = 205
                    repository.lifts[1].bodyweightAtLift = repository.currentProfile.bodyweightPounds
                    repository.lifts[1].bodyweightMultiple = 205 / repository.currentProfile.bodyweightPounds
                    for (movement, ownWeight, rivalWeight) in [
                        (CompetitiveMovement.backSquat, 405.0, 365.0),
                        (CompetitiveMovement.conventionalDeadlift, 455.0, 495.0),
                        (CompetitiveMovement.standingBarbellOverheadPress, 115.0, 155.0),
                        (CompetitiveMovement.bentOverBarbellRow, 135.0, 185.0),
                        (CompetitiveMovement.dumbbellBenchPress, 65.0, 90.0)
                    ] {
                        for (template, weight) in [(currentUserLift, ownWeight), (athleteLift, rivalWeight)] {
                            var lift = template
                            lift.id = UUID()
                            lift.exerciseID = movement.canonicalExerciseID
                            lift.exerciseName = movement.title
                            lift.competitiveMovement = movement
                            lift.weight = weight
                            lift.weightPerHand = movement.recordsWeightPerHand
                            if movement == .standingBarbellOverheadPress || movement == .bentOverBarbellRow || movement == .dumbbellBenchPress {
                                lift.repetitions = 8
                                lift.isActualOneRepMax = false
                            }
                            lift.normalizedWeightKilograms = RankingCalculator.poundsToKilograms(weight)
                            lift.estimatedOneRepMax = RankingCalculator.epleyOneRepMax(weight: weight, repetitions: lift.repetitions)
                            lift.bodyweightAtLift = template.userID == athlete.id ? athlete.bodyweightPounds : repository.currentProfile.bodyweightPounds
                            lift.bodyweightMultiple = weight / lift.bodyweightAtLift
                            repository.lifts.append(lift)
                        }
                    }
                    for (exerciseID, ownWeight, rivalWeight, perHand) in [
                        ("incline_db_press", 55.0, 80.0, true),
                        ("bb_close_grip_bench", 155.0, 225.0, false),
                        ("triceps_pressdown", 50.0, 70.0, false),
                        ("leg_press", 360.0, 410.0, false),
                        ("db_split_squat", 40.0, 50.0, true),
                        ("seated_leg_curl", 90.0, 110.0, false),
                        ("romanian_deadlift", 185.0, 225.0, false),
                        ("hip_thrust", 225.0, 275.0, false),
                        ("db_seated_press", 40.0, 60.0, true),
                        ("cable_lateral_raise", 15.0, 20.0, false),
                        ("overhead_triceps_extension", 40.0, 60.0, false)
                    ] {
                        guard let exercise = repository.trainingExerciseCatalog.first(where: { $0.id == exerciseID }) else { continue }
                        for (template, weight) in [(currentUserLift, ownWeight), (athleteLift, rivalWeight)] {
                            var lift = template
                            lift.id = UUID()
                            lift.exerciseID = exerciseID
                            lift.exerciseName = exercise.name
                            lift.competitiveMovement = nil
                            lift.weight = weight
                            lift.weightPerHand = perHand
                            lift.repetitions = 8
                            lift.isActualOneRepMax = false
                            lift.normalizedWeightKilograms = RankingCalculator.poundsToKilograms(weight)
                            lift.estimatedOneRepMax = RankingCalculator.epleyOneRepMax(weight: weight, repetitions: 8)
                            lift.bodyweightAtLift = template.userID == athlete.id ? athlete.bodyweightPounds : repository.currentProfile.bodyweightPounds
                            lift.bodyweightMultiple = weight / lift.bodyweightAtLift
                            lift.variation = exercise.equipment == "Machine" ? (exerciseID == "leg_press" ? "Plate-loaded" : "Stack") : exercise.equipment
                            lift.remoteVideoURL = nil
                            lift.evidenceStatus = .selfReported
                            lift.verificationStatus = .selfReported
                            lift.caption = "Accessory comparison demo"
                            repository.lifts.append(lift)
                        }
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingFocusedWorkoutSet") {
                let workoutID = UUID(uuidString: "D0000000-0000-0000-0000-000000000001")!
                let exerciseID = UUID(uuidString: "D0000000-0000-0000-0000-000000000002")!
                let exercise = WorkoutExerciseSnapshot(
                    id: exerciseID,
                    sourcePrescriptionID: nil,
                    exerciseID: "barbell_bench_press",
                    exerciseName: "Barbell Bench Press",
                    bodyPart: "Chest",
                    equipment: "Barbell",
                    targetSets: 12,
                    targetReps: "5",
                    restSeconds: 180,
                    order: 0,
                    notes: ""
                )
                let sets = (1...12).map { setNumber in
                    WorkoutSetLog(
                        id: UUID(uuidString: "D0000000-0000-0000-0000-\(String(format: "%012d", setNumber + 2))")!,
                        prescriptionID: exerciseID,
                        performedAt: .now,
                        setNumber: setNumber,
                        weight: 225,
                        reps: 5,
                        rpe: 8,
                        isWarmup: false,
                        isComplete: true,
                        workoutID: workoutID,
                        recordedUnit: .pounds
                    )
                }
                repository.completedWorkouts = [CompletedWorkout(
                    id: workoutID,
                    source: .freestyle,
                    sourceSessionID: nil,
                    sourcePlanID: nil,
                    name: "Set-focus test workout",
                    dayLabel: "Today",
                    startedAt: .now.addingTimeInterval(-3_600),
                    completedAt: .now,
                    duration: 3_600,
                    effort: 3,
                    notes: "",
                    gymID: nil,
                    bodyweight: currentProfile.bodyweightPounds,
                    unit: .pounds,
                    exercises: [exercise],
                    sets: sets,
                    linkedSubmissionIDs: []
                )]
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingNoActiveWorkout") {
                repository.discardActiveWorkout()
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingFreshBodyweightEditor") {
                repository.bodyweightEntries = []
                repository.currentProfile.bodyweightPounds = 247
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingWorkoutCelebration") ||
                ProcessInfo.processInfo.arguments.contains("-uiTestingWorkoutCelebrationNoRecords") {
                seedWorkoutCelebrationFixture(
                    withRecords: ProcessInfo.processInfo.arguments.contains("-uiTestingWorkoutCelebration")
                )
            } else if ProcessInfo.processInfo.arguments.contains("-uiTestingPlannedActiveWorkout") ||
                ProcessInfo.processInfo.arguments.contains("-uiTestingCompletedPlannedWorkout") ||
                ProcessInfo.processInfo.arguments.contains("-uiTestingSingleSessionProgram") {
                repository.discardActiveWorkout()
                if let session = repository.workoutSessions.first(where: { session in
                    repository.workoutPrescriptions.contains { $0.sessionID == session.id }
                }) {
                    if ProcessInfo.processInfo.arguments.contains("-uiTestingSingleSessionProgram"),
                       let week = repository.workoutWeeks.first(where: { $0.id == session.weekID }),
                       let prescription = repository.workoutPrescriptions.first(where: { $0.sessionID == session.id }) {
                        let weekIDs = Set(repository.workoutWeeks.filter { $0.planID == week.planID }.map(\.id))
                        let sessionIDs = Set(repository.workoutSessions.filter { weekIDs.contains($0.weekID) }.map(\.id))
                        let prescriptionIDs = Set(repository.workoutPrescriptions.filter { sessionIDs.contains($0.sessionID) }.map(\.id))
                        repository.workoutSessions.removeAll { sessionIDs.contains($0.id) && $0.id != session.id }
                        repository.workoutPrescriptions.removeAll { sessionIDs.contains($0.sessionID) && $0.id != prescription.id }
                        if let index = repository.workoutPrescriptions.firstIndex(where: { $0.id == prescription.id }) {
                            repository.workoutPrescriptions[index].sets = 1
                        }
                        repository.workoutSetLogs.removeAll { $0.workoutID == nil && prescriptionIDs.contains($0.prescriptionID) }
                        repository.completedWorkouts.removeAll { $0.sourcePlanID == week.planID }
                    }
                    let startedWorkout = repository.startWorkout(
                        session: session,
                        planID: repository.workoutWeeks.first { $0.id == session.weekID }?.planID,
                        gymID: nil,
                        bodyweight: currentProfile.bodyweightPounds,
                        unit: currentProfile.preferredUnit
                    )
                    if let startedWorkout,
                       let firstLog = repository.workoutSetLogs.first(where: { $0.workoutID == startedWorkout.id }) {
                        var log = firstLog
                        log.weight = 225
                        log.reps = 5
                        repository.updateWorkoutSetLog(log)
                        _ = repository.applyWorkoutSetCompletion(logID: log.id, isComplete: true, source: .manual)
                        if ProcessInfo.processInfo.arguments.contains("-uiTestingCompletedPlannedWorkout") {
                            _ = repository.finishActiveWorkout(effort: 3, notes: "", at: .now.addingTimeInterval(1))
                        }
                    }
                }
            } else if ProcessInfo.processInfo.arguments.contains("-uiTestingActiveWorkout") {
                repository.discardActiveWorkout()
                _ = repository.startFreestyleWorkout(
                    name: UserDefaults.standard.string(forKey: "uiTestingWorkoutName") ?? "Upper Strength",
                    gymID: nil,
                    bodyweight: currentProfile.bodyweightPounds,
                    unit: currentProfile.preferredUnit
                )
                let shouldAddExercise = ProcessInfo.processInfo.arguments.contains("-uiTestingActiveWorkoutWithExercise") ||
                    ProcessInfo.processInfo.arguments.contains("-uiTestingCompletedActiveSet")
                if shouldAddExercise,
                   let bench = trainingExerciseLibrary.first(where: { $0.id == "barbell_bench_press" }) {
                    repository.addExercisesToActiveWorkout([bench])
                    if ProcessInfo.processInfo.arguments.contains("-uiTestingCompletedActiveSet"),
                       var log = repository.workoutSetLogs.first(where: { $0.workoutID == repository.activeWorkout?.id }) {
                        log.weight = 225
                        log.reps = 5
                        repository.updateWorkoutSetLog(log)
                        _ = repository.applyWorkoutSetCompletion(
                            logID: log.id,
                            isComplete: true,
                            source: .manual
                        )
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-uiTestingEmptyCurrentUserLifts") {
                repository.lifts.removeAll { $0.userID == repository.currentProfile.id }
            }
            return
        }
#endif
        guard sessionStore.isAuthenticationConfigured else {
            accountStatus = .configurationRequired
            return
        }
        var generation = sessionStore.accountGeneration
        var verifiedAccount = false
        do {
            let restored = try await sessionStore.restoreAccountSession()
            guard accountStatus == .restoring, sessionStore.accountGeneration == restored.generation else { return }
            generation = restored.generation
            guard restored.session != nil else {
                accountMessage = nil
                accountStatus = .signedOut
                return
            }
            verifiedAccount = true
            if let appleUserIdentifier = AppleIdentityStore.userIdentifier {
                let credentialState = await AppleIdentityStore.credentialState(for: appleUserIdentifier)
                guard sessionStore.accountGeneration == generation, accountStatus == .restoring else { return }
                if let credentialState, [.revoked, .notFound, .transferred].contains(credentialState) {
                    await handleAppleCredentialRevoked()
                    return
                }
            }
            try await loadAuthenticatedAccount(expectedGeneration: generation)
        } catch is CancellationError {
            return
        } catch {
            guard sessionStore.accountGeneration == generation, accountStatus == .restoring else { return }
            let message = userMessage(error)
            sessionStore.clearRemoteAccountState()
            accountSocialStore.clear()
            profilePhotoStore.clearMemoryCache()
            if !verifiedAccount, error as? LiftRankServiceError == .sessionExpired {
                accountMessage = message
                accountStatus = .signedOut
            } else {
                accountMessage = nil
                accountStatus = .failure(message)
            }
        }
    }

    func signUp(email: String, password: String) async {
        await performAccountOperation {
            AppleIdentityStore.clear()
            self.accountSession = try await self.sessionStore.signUp(email: email, password: password)
            if try await self.sessionStore.hasRestorableSession() == false {
                self.accountMessage = "Check your email to confirm your account, then sign in."
                self.accountStatus = .signedOut
            } else {
                try await self.loadAuthenticatedAccount()
                await self.track(.signupCompleted)
            }
        }
    }

    func resendConfirmationEmail(email: String) async {
        await performAccountOperation {
            try await self.sessionStore.resendConfirmation(email: email)
            self.accountMessage = "A new confirmation email is on the way."
        }
    }

    func signIn(email: String, password: String) async {
        await performAccountOperation {
            AppleIdentityStore.clear()
            self.accountSession = try await self.sessionStore.signIn(email: email, password: password)
            try await self.loadAuthenticatedAccount()
        }
    }

    func signInWithApple(
        identityToken: String,
        nonce: String,
        appleUserIdentifier: String,
        fullName: String?
    ) async {
        await performAccountOperation {
            guard !appleUserIdentifier.isEmpty else { throw LiftRankServiceError.invalidCredentials }
            guard AppleIdentityStore.save(userIdentifier: appleUserIdentifier, fullName: fullName) else {
                throw LiftRankServiceError.server("Lift Rivals could not securely save your Apple authorization. Please try again.")
            }
            self.accountSession = try await self.sessionStore.signInWithApple(identityToken: identityToken, nonce: nonce)
            try await self.loadAuthenticatedAccount()
        }
    }

    func consumePendingAppleFullName() {
        AppleIdentityStore.clearPendingFullName()
    }

    func handleAppleCredentialRevoked() async {
        guard AppleIdentityStore.hasStoredCredential else { return }
        guard isAuthenticated || accountSession != nil else {
            AppleIdentityStore.clear()
            return
        }
        // A revoked Apple credential still requires cleanup on error, but never for a replacement session.
        guard (try? await sessionStore.signOut()) != false else { return }
        AppleIdentityStore.clear()
        sessionStore.clearRemoteAccountState()
        accountSocialStore.clear()
        notificationStore.clear()
        workoutPRSubmissionStore.clearAccountScopedMedia()
        postAuthenticationRefreshTask?.cancel()
        profileStore.invalidateVisitorCardRequests()
        competitionStore.invalidatePlaybackURLs()
        bodyweightHistoryRequestID = nil
        pendingBodyweightRefreshOwnerID = nil
        repository.clearLocalUserData()
        isLoadingInitialTrainingData = false
        profilePhotoStore.removeNamespace(.authenticated)
        accountStatus = sessionStore.isAuthenticationConfigured ? .signedOut : .configurationRequired
        accountMessage = "Your Apple authorization is no longer available. Sign in again to continue."
    }

    func requestPasswordReset(email: String) async {
        await performAccountOperation {
            try await self.sessionStore.requestPasswordReset(email: email)
            self.accountMessage = "If an account can receive a reset email, instructions are on the way."
            self.accountStatus = .signedOut
        }
    }

    func handleAuthCallback(_ url: URL) async {
        guard url.scheme?.lowercased() == "liftrank",
              url.host?.lowercased() == "auth-callback" else { return }
        guard beginAccountMutation() else { return }
        defer { endAccountMutation() }
        let isRecovery = Self.authCallbackValue(named: "type", in: url) == "recovery"
        let replacesStartupRestore = accountStatus == .restoring
        var generation = sessionStore.accountGeneration
        showingPasswordUpdate = false
        do {
            generation = try await sessionStore.handleAuthCallback(url)
            guard sessionStore.accountGeneration == generation, !Task.isCancelled else { return }
            if isRecovery {
                accountStatus = .signedOut
                showingPasswordUpdate = true
            } else {
                try await loadAuthenticatedAccount(expectedGeneration: generation)
            }
        } catch {
            guard sessionStore.accountGeneration == generation, !Task.isCancelled else { return }
            let message = userMessage(error)
            if replacesStartupRestore, accountStatus == .restoring {
                sessionStore.clearRemoteAccountState()
                accountStatus = .failure(message)
            } else {
                accountMessage = message
            }
        }
    }

    func updatePassword(_ password: String) async {
        await performAccountOperation {
            guard password.count >= 10 else {
                throw LiftRankServiceError.invalidInput("Use at least 10 characters for your password.")
            }
            try await self.sessionStore.updatePassword(password)
            self.showingPasswordUpdate = false
            self.accountMessage = "Your password has been updated."
            do {
                try await self.loadAuthenticatedAccount()
            } catch {
                self.accountStatus = .signedOut
                self.accountMessage = "Your password has been updated, but your account could not be loaded. Sign in again to continue."
            }
        }
    }

    private static func authCallbackValue(named name: String, in url: URL) -> String? {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let value = queryItems.first(where: { $0.name == name })?.value { return value }
        guard let fragment = url.fragment else { return nil }
        return URLComponents(string: "https://callback.invalid/?\(fragment)")?
            .queryItems?.first(where: { $0.name == name })?.value
    }

    func enterDemoMode() async {
#if DEBUG
        guard Self.allowsDemoMode else { return }
        selectedWorkoutPlanID = PersonalWorkoutPlanCatalog.planID
        installServiceContainer(.demo(repository: repository))
        do {
            let profile = try await sessionStore.enterDemoAuthentication()
            profileStore.saveProfile(profile)
            activeWorkoutStore.synchronizeAccountScope()
            await synchronizeCompletedWorkoutHistory()
            await synchronizeWorkoutPlans()
            _ = repository.seedDemoProgramHistoryIfNeeded()
            repository.seedDemoStrengthTrendsIfNeeded()
            repository.seedDemoTrainingGoalsIfNeeded(profileID: profile.id)
            restoreSelectedWorkoutPlanIfNeeded()
            repository.seedDemoLeaderboardDataIfNeeded()
            accountStatus = .demo
        } catch {
            accountMessage = userMessage(error)
            accountStatus = sessionStore.isAuthenticationConfigured ? .signedOut : .configurationRequired
        }
#endif
    }

    func enterGuestMode() async {
        await performAccountOperation {
            let session = try await self.sessionStore.signInAnonymously()
            self.accountSession = session
            self.selectedTab = 0
            try await self.loadAuthenticatedAccount()
        }
    }

    func addEmailToGuestAccount(email: String, password: String) async {
        await performAccountOperation {
            guard self.isGuestMode else { throw LiftRankServiceError.permissionDenied }
            guard password.count >= 10 else {
                throw LiftRankServiceError.invalidInput("Use at least 10 characters for your password.")
            }
            let session = try await self.sessionStore.addEmailToGuestAccount(email: email, password: password)
            self.accountSession = session
            self.accountMessage = "Check your email to finish adding it to your account."
        }
    }

    func signOutAccount() async {
        guard beginAccountMutation() else { return }
        defer { endAccountMutation() }
        pushRegistrationError = nil
        notificationDestinationTask?.cancel()
        notificationDestinationTask = nil
        notificationDestinationLoading = false
        friendActivityShareError = nil
        let wasDemoMode = isDemoMode
        let generation = sessionStore.accountGeneration
        if isAuthenticated, !wasDemoMode { await notificationStore.revokeCurrentDevice() }
        guard generation == sessionStore.accountGeneration else { return }
        do {
            guard try await sessionStore.signOut() else { return }
        } catch {
            accountMessage = userMessage(error)
            return
        }
        AppleIdentityStore.clear()
        if wasDemoMode { installServiceContainer(launchServiceContainer) }
        sessionStore.clearRemoteAccountState()
        accountSocialStore.clear()
        notificationStore.clear()
        workoutPRSubmissionStore.clearAccountScopedMedia()
        postAuthenticationRefreshTask?.cancel()
        profileStore.invalidateVisitorCardRequests()
        competitionStore.invalidatePlaybackURLs()
        bodyweightHistoryRequestID = nil
        pendingBodyweightRefreshOwnerID = nil
        repository.clearLocalUserData()
        isLoadingInitialTrainingData = false
        profilePhotoStore.removeNamespace(.authenticated)
        accountStatus = sessionStore.isAuthenticationConfigured ? .signedOut : .configurationRequired
        showingPasswordUpdate = false
    }

    private func installServiceContainer(_ container: AppServiceContainer) {
        serviceContainer = container
        forumStore.updateService(container.forum)
        sessionStore.updateServices(
            authenticationService: container.authentication,
            legalAcceptanceService: container.legalAcceptances,
            accountDeletionService: container.accountDeletion
        )
        competitionStore.updateServices(
            liftService: container.lifts,
            leaderboardService: container.leaderboards,
            verificationService: container.verification,
            mediaUploadService: container.media,
            analyticsService: container.analytics
        )
        profileStore.updateService(container.profile)
        accountSocialStore.updateServices(
            gymService: container.gyms,
            gymMembershipService: container.gymMemberships,
            profileService: container.profile,
            socialService: container.social
        )
        notificationStore.updateService(container.notifications)
        analyticsStore.updateService(container.analytics)
    }

    func deleteAuthenticatedAccount(appleAuthorizationCode: String? = nil) async {
        await performAccountOperation {
            guard self.isAuthenticated, !self.isDemoMode else { throw LiftRankServiceError.permissionDenied }
            guard self.accountSession?.userID == self.currentProfile.id else { throw LiftRankServiceError.sessionExpired }
            let ownerID = self.currentProfile.id
            guard try await self.sessionStore.deleteAuthenticatedAccount(appleAuthorizationCode: appleAuthorizationCode),
                  self.currentProfile.id == ownerID else { return }
            self.notificationDestinationTask?.cancel()
            self.notificationDestinationTask = nil
            self.notificationDestinationLoading = false
            self.notificationNavigationMessage = nil
            self.router.forumPostToOpen = nil
            self.router.forumCommentToOpen = nil
            LiftRankApplicationDelegate.pendingDestination = nil
            self.notificationStore.clear()
            self.postAuthenticationRefreshTask?.cancel()
            self.workoutPRSubmissionStore.clearAccountScopedMedia()
            self.competitionStore.clearLiftVideoRecovery(ownerID: ownerID)
            self.profileStore.invalidateVisitorCardRequests()
            self.competitionStore.invalidatePlaybackURLs()
            self.bodyweightHistoryRequestID = nil
            self.pendingBodyweightRefreshOwnerID = nil
            self.repository.clearLocalUserData()
            self.profilePhotoStore.removeNamespace(.authenticated)
            self.sessionStore.clearRemoteAccountState()
            self.accountSocialStore.clear()
            AppleIdentityStore.clear()
            self.accountStatus = self.sessionStore.isAuthenticationConfigured ? .signedOut : .configurationRequired
            self.accountMessage = "Your account has been deleted."
        }
    }

    func saveAuthenticatedProfile(
        _ draft: ProfileDraft,
        allowUsernameChange: Bool = false
    ) async throws {
        guard CommunityContentPolicy.allows(draft.username, draft.displayName, draft.bio) else {
            throw LiftRankServiceError.invalidInput(CommunityContentPolicy.rejectionMessage)
        }
        let wasAwaitingOnboardingCompletion = accountStatus == .needsOnboarding
        if allowUsernameChange {
            _ = try await profileStore.changeAuthenticatedUsername(
                draft.username,
                retainingDemoProfiles: sessionStore.usesDemoAuthenticationService
            )
        }
        var uploadReadyDraft = draft
        uploadReadyDraft.avatarPath = try await uploadProfilePhotoIfNeeded(avatarPath: draft.avatarPath)
        let profile = try await profileStore.saveAuthenticatedProfile(
            uploadReadyDraft,
            retainingDemoProfiles: sessionStore.usesDemoAuthenticationService
        )
        authenticatedPrivacy = profile.privacy
        if profile.onboardingCompleted {
            if wasAwaitingOnboardingCompletion { await track(.onboardingCompleted) }
            try await refreshLegalAcceptanceStatus()
        } else {
            accountStatus = .needsOnboarding
        }
        await refreshRemoteSocialState()
        if wasAwaitingOnboardingCompletion, let userID = accountSession?.userID {
            schedulePostAuthenticationRefresh(for: userID)
        }
    }

    func fetchStrengthGoalTargets() async throws -> [String: Double]? {
        try await serviceContainer.profile.strengthGoalTargets()
    }

    func saveStrengthGoalTargets(_ targets: [String: Double]) async throws {
        try await serviceContainer.profile.saveStrengthGoalTargets(targets)
    }

    func saveTrainingGoals(_ goalIDs: [String]) async throws {
        try await serviceContainer.profile.saveTrainingGoals(goalIDs)
    }

    func searchCities(countryCode: String, region: String, query: String, limit: Int = 8) async -> [LocationCitySuggestion] {
        do {
            return try await serviceContainer.locations.searchCities(
                countryCode: countryCode,
                region: region,
                query: query,
                limit: limit
            )
        } catch {
            return LaunchLocationCatalog.citySuggestions(
                countryCode: countryCode,
                regionName: region,
                query: query,
                limit: limit
            )
        }
    }

    func acceptCurrentLegalDocuments() async {
        await performAccountOperation {
            guard self.isAuthenticated, !self.isDemoMode else { throw LiftRankServiceError.permissionDenied }
            try await self.sessionStore.acceptCurrentLegalDocuments()
            if let userID = self.accountSession?.userID {
                self.schedulePostAuthenticationRefresh(for: userID)
            }
            await self.retryFriendActivityShares()
        }
    }

    func refreshRemoteSocialState() async {
        guard isAuthenticated else { return }
        do {
            try await accountSocialStore.refreshDirectoryAndRelationships()
        } catch { accountMessage = userMessage(error) }
    }

    private func loadAuthenticatedAccount(expectedGeneration: Int? = nil) async throws {
        let generation = expectedGeneration ?? sessionStore.accountGeneration
        guard sessionStore.accountGeneration == generation else { throw CancellationError() }
        guard let accountUserID = accountSession?.userID else { throw LiftRankServiceError.sessionExpired }
        let profile = try await profileStore.fetchAuthenticatedProfile()
        guard sessionStore.accountGeneration == generation, accountSession?.userID == accountUserID,
              profile.id == accountUserID else { throw LiftRankServiceError.sessionExpired }
        let pendingAvatarPath = await profilePhotoStore.pendingUploadPathWithoutBlockingUI(
            userID: accountUserID,
            mode: .authenticated
        )
        guard sessionStore.accountGeneration == generation else { throw CancellationError() }
        if repository.currentProfile.id != accountUserID {
            workoutPRSubmissionStore.clearAccountScopedMedia()
            profileStore.invalidateVisitorCardRequests()
            competitionStore.invalidatePlaybackURLs()
            bodyweightHistoryRequestID = nil
            pendingBodyweightRefreshOwnerID = nil
            repository.clearLocalUserData()
        }
        profileStore.applyAuthenticatedProfile(
            profile,
            retainingDemoProfiles: sessionStore.usesDemoAuthenticationService
        )
        activeWorkoutStore.synchronizeAccountScope()
        restoreSelectedWorkoutPlanIfNeeded()
        if profile.avatarPath == nil, let pendingAvatarPath {
            var localProfile = repository.currentProfile
            localProfile.avatarPath = pendingAvatarPath
            profileStore.saveProfile(localProfile)
            do {
                localProfile.avatarPath = try await uploadProfilePhotoIfNeeded(avatarPath: pendingAvatarPath)
                guard sessionStore.accountGeneration == generation, accountSession?.userID == accountUserID,
                      repository.currentProfile.id == accountUserID else {
                    throw LiftRankServiceError.sessionExpired
                }
                profileStore.saveProfile(localProfile)
            } catch {
                guard sessionStore.accountGeneration == generation, accountSession?.userID == accountUserID,
                      repository.currentProfile.id == accountUserID else {
                    throw LiftRankServiceError.sessionExpired
                }
                accountMessage = userMessage(error)
            }
        } else if let remoteAvatarPath = profile.avatarPath {
            profilePhotoStore.markUploadComplete(avatarPath: remoteAvatarPath)
        }
        guard sessionStore.accountGeneration == generation, accountSession?.userID == accountUserID,
              repository.currentProfile.id == accountUserID else {
            throw LiftRankServiceError.sessionExpired
        }
        authenticatedPrivacy = profile.privacy
        if profile.onboardingCompleted {
            AppleIdentityStore.clearPendingFullName()
            try await refreshLegalAcceptanceStatus()
        } else {
            outstandingLegalDocuments = []
            accountStatus = .needsOnboarding
        }
        guard sessionStore.accountGeneration == generation, accountSession?.userID == accountUserID,
              repository.currentProfile.id == accountUserID else { throw LiftRankServiceError.sessionExpired }
        schedulePostAuthenticationRefresh(for: accountUserID)
        await cacheAuthenticatedProfilePhotoIfNeeded()
        Task { [weak self] in await self?.retryFriendActivityShares() }
    }

    private func schedulePostAuthenticationRefresh(for userID: UUID) {
        guard accountStatus == .authenticated || accountStatus == .guest else { return }
        postAuthenticationRefreshTask?.cancel()
        isLoadingInitialTrainingData = true
        postAuthenticationRefreshTask = Task { [weak self] in
            await Task.yield()
            await self?.runPostAuthenticationRefresh(for: userID)
        }
    }

    private func runPostAuthenticationRefresh(for userID: UUID) async {
        guard accountSession?.userID == userID,
              repository.currentProfile.id == userID,
              accountStatus == .authenticated || accountStatus == .guest,
              !Task.isCancelled else { return }
        let trainingSyncID = OSSignpostID(log: Self.launchLog)
        os_signpost(.begin, log: Self.launchLog, name: "Initial training sync", signpostID: trainingSyncID)
        async let planRefresh: Void = synchronizeWorkoutPlans(force: false)
        async let historyRefresh: Void = synchronizeCompletedWorkoutHistory(force: false)
        async let launchRefresh: Void = refreshProductionLaunchData()
        _ = await (planRefresh, historyRefresh, launchRefresh)
        os_signpost(.end, log: Self.launchLog, name: "Initial training sync", signpostID: trainingSyncID)
        guard accountSession?.userID == userID,
              repository.currentProfile.id == userID,
              accountStatus == .authenticated || accountStatus == .guest,
              !Task.isCancelled else { return }
        refreshAchievementUnlocks()
        isLoadingInitialTrainingData = false
        await refreshRemoteSocialState()
        guard accountSession?.userID == userID,
              repository.currentProfile.id == userID,
              accountStatus == .authenticated || accountStatus == .guest,
              !Task.isCancelled else { return }
        await synchronizeAuthenticatedBodyweightEntries(for: userID)
        guard accountSession?.userID == userID,
              repository.currentProfile.id == userID,
              accountStatus == .authenticated || accountStatus == .guest,
              !Task.isCancelled else { return }
        await track(.weeklyReturn)
        await requestPushRegistrationIfNeeded()
    }

    @discardableResult
    func retryPendingBodyweightRefresh(for ownerID: UUID) async -> Bool {
        guard accountSession?.userID == ownerID, repository.currentProfile.id == ownerID,
              isAuthenticated, !isDemoMode else { return false }
        guard pendingBodyweightRefreshOwnerID == ownerID else { return true }
        return await synchronizeAuthenticatedBodyweightEntries(for: ownerID, reportsFailure: false)
    }

    @discardableResult
    func synchronizeAuthenticatedBodyweightEntries(for userID: UUID, reportsFailure: Bool = true) async -> Bool {
        guard accountSession?.userID == userID, repository.currentProfile.id == userID,
              !Task.isCancelled else { return false }
        // Reset any previous account's progress cache before applying this viewer's history.
        _ = trainingProgressStore.bodyweightEntries
        let requestID = UUID()
        bodyweightHistoryRequestID = requestID
        do {
            let history = try await profileStore.fetchBodyweightHistory(ownerID: userID)
            guard accountSession?.userID == userID, repository.currentProfile.id == userID,
                  accountStatus == .authenticated || accountStatus == .guest,
                  !Task.isCancelled else { return false }
            guard bodyweightHistoryRequestID == requestID else { return true }
            if repository.bodyweightEntries != history.entries {
                repository.bodyweightEntries = history.entries
            }
            let currentPounds = history.currentPounds ?? 0
            if repository.currentProfile.bodyweightPounds != currentPounds {
                var profile = repository.currentProfile
                profile.bodyweightPounds = currentPounds
                profileStore.saveProfile(profile)
            }
            repository.persistWorkoutSnapshotWithoutBlockingUI()
            if pendingBodyweightRefreshOwnerID == userID { pendingBodyweightRefreshOwnerID = nil }
            return true
        } catch {
            guard accountSession?.userID == userID, repository.currentProfile.id == userID,
                  accountStatus == .authenticated || accountStatus == .guest,
                  !Task.isCancelled else { return false }
            guard bodyweightHistoryRequestID == requestID else { return true }
            if reportsFailure { accountMessage = userMessage(error) }
            return false
        }
    }

    private func refreshLegalAcceptanceStatus() async throws {
        try await sessionStore.refreshLegalAcceptanceStatus()
    }

    func track(_ name: AnalyticsEventName, properties: [String: String] = [:]) async {
        await analyticsStore.track(name, userID: accountSession?.userID, properties: properties)
    }

    func track(_ name: AnalyticsEventName, userID: UUID, properties: [String: String] = [:]) async {
        await analyticsStore.track(name, userID: userID, properties: properties)
    }

    func refreshNotificationAuthorization() async {
        notificationAuthorizationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestPushRegistrationIfNeeded(requestPermission: Bool = false) async {
        await refreshNotificationAuthorization()
#if DEBUG
        return
#else
        guard features.pushNotifications,
              accountStatus == .authenticated,
              !isDemoMode,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        else { return }
        let center = UNUserNotificationCenter.current()
        pushRegistrationError = nil
        if requestPermission && notificationAuthorizationStatus == .notDetermined {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .badge, .sound])
                await refreshNotificationAuthorization()
            } catch {
                pushRegistrationError = "Couldn’t enable notifications. Try again."
                return
            }
        }
        let authorized = [.authorized, .provisional, .ephemeral].contains(notificationAuthorizationStatus)
        if authorized { await MainActor.run { UIApplication.shared.registerForRemoteNotifications() } }
#endif
    }

    func registerPushToken(_ token: String) async {
#if DEBUG
        return
#else
        guard features.pushNotifications,
              accountStatus == .authenticated,
              let userID = accountSession?.userID,
              !token.isEmpty else { return }
        guard let pushEnvironment = NotificationStore.pushEnvironment(
            signingEnvironment: Bundle.main.object(forInfoDictionaryKey: "LIFTRANK_APNS_ENVIRONMENT") as? String
        ) else {
            pushRegistrationError = "Notifications aren’t configured for this build. Contact support."
            return
        }
        do {
            try await notificationStore.registerPushToken(token, userID: userID, environment: pushEnvironment)
            if accountSession?.userID == userID { pushRegistrationError = nil }
        } catch {
            if accountSession?.userID == userID {
                pushRegistrationError = "Couldn’t connect notifications. Try again."
            }
        }
#endif
    }

    func synchronizeCompletedWorkoutHistory(force: Bool = true) async {
        guard isAuthenticated, !isDemoMode else { return }
        await workoutSyncStore.synchronizeCompletedWorkoutHistory(force: force)
    }

    func synchronizeWorkoutPlans(force: Bool = true) async {
        guard isAuthenticated, !isDemoMode else { return }
        await workoutSyncStore.synchronizeWorkoutPlans(force: force)
        restoreSelectedWorkoutPlanIfNeeded()
    }

    func refreshProductionLaunchData() async {
        guard isAuthenticated, !isDemoMode else { return }
        async let competitionRefresh = competitionStore.refreshProductionData()
        async let notificationRefresh: Void = notificationStore.refreshProductionData()
        async let blockRefresh: Void = accountSocialStore.refreshBlocks()
        _ = await (competitionRefresh, notificationRefresh, blockRefresh)
    }

    var canPresentRemoteData: Bool {
        isDemoMode || (isRemotePresentationActive && isAuthenticated
            && remotePresentationViewerID == currentProfile.id && accountSession?.userID == currentProfile.id)
    }

    func setRemotePresentationActive(_ active: Bool) {
        let shouldInvalidate = !isTrackingRemotePresentation || isRemotePresentationActive != active
        isTrackingRemotePresentation = true
        isRemotePresentationActive = active
        if shouldInvalidate { invalidateRemotePresentation() }
        if active { Task { await verifyRemotePresentation() } }
    }

    func invalidateRemotePresentation() {
        remotePresentationCheck?.cancel()
        remotePresentationCheck = nil
        remotePresentationGeneration = UUID()
        remotePresentationViewerID = nil
        remotePresentationError = nil
        notificationDestinationTask?.cancel()
        notificationDestinationTask = nil
        notificationDestinationLoading = false
        clearPendingForumNotification()
        profileStore.invalidateVisitorCardRequests()
        competitionStore.invalidatePlaybackURLs()
        notificationStore.suspendPresentation(retainingLocalItems: isDemoMode)
        guard !isDemoMode else { return }
        competitionStore.suspendRemotePresentation()
    }

    func verifyRemotePresentation() async {
        guard isTrackingRemotePresentation, isRemotePresentationActive else { return }
        if isDemoMode {
            competitionStore.resumeRemotePresentation(isDemo: true)
            notificationStore.resumePresentation()
            return
        }
        guard accountStatus == .authenticated || accountStatus == .guest,
              let viewerID = accountSession?.userID, viewerID == currentProfile.id,
              pendingBlockChanges == 0, remotePresentationViewerID != viewerID,
              remotePresentationCheck == nil else { return }
        remotePresentationError = nil
        let generation = remotePresentationGeneration
        let check = Task { @MainActor in
            defer {
                if remotePresentationGeneration == generation { remotePresentationCheck = nil }
            }
            do {
                let verifiedViewerID = try await serviceContainer.authentication.verifiedViewerID()
                guard !Task.isCancelled, remotePresentationGeneration == generation,
                      accountSession?.userID == viewerID, currentProfile.id == viewerID else { return }
                guard verifiedViewerID == viewerID else {
                    remotePresentationError = verifiedViewerID == nil
                        ? "Sign in again to load account content."
                        : "The signed-in account changed. Sign in again to load account content."
                    return
                }
                competitionStore.resumeRemotePresentation()
                notificationStore.resumePresentation()
                remotePresentationViewerID = viewerID
                // Ready with the same epoch as all subsequent view reads.
                async let lifts: Void = refreshProductionLifts()
                async let inbox: Void = notificationStore.refreshProductionData()
                _ = await (lifts, inbox)
            } catch {
                guard !Task.isCancelled, remotePresentationGeneration == generation,
                      accountSession?.userID == viewerID, currentProfile.id == viewerID else { return }
                remotePresentationError = "Couldn’t verify your account. Check your connection and try again."
            }
        }
        remotePresentationCheck = check
        await check.value
    }

    func isBlocked(_ userID: UUID) -> Bool { accountSocialStore.isBlocked(userID) }

    var suggestedTrainingRivals: [(profile: UserProfile, reason: String)] {
        let visibleLifts = lifts.filter {
            $0.visibility == .publicLift && $0.resolvedModerationStatus == .clear &&
            $0.normalizedWeightKilograms > 0
        }
        let ownLifts = visibleLifts.filter { $0.userID == currentProfile.id }
        let candidates = profiles.filter {
            $0.id != currentProfile.id && $0.profileAudience == .publicProfile && !isBlocked($0.id)
        }.compactMap { profile -> (profile: UserProfile, reason: String, score: Double)? in
            let sameAge = !profile.hideExactAge && profile.ageGroup != "Hidden" &&
                !profile.ageGroup.isEmpty && profile.ageGroup == currentProfile.ageGroup
            let sameFocus = currentProfile.trainingFocus != nil && profile.trainingFocus == currentProfile.trainingFocus
            let profileLifts = visibleLifts.filter { $0.userID == profile.id }
            var closest: (gap: Double, exercise: String)?
            for lift in profileLifts {
                let comparable = ownLifts.filter {
                    $0.exerciseID == lift.exerciseID && $0.repetitions == lift.repetitions &&
                    $0.equipmentType == lift.equipmentType && $0.variation == lift.variation &&
                    $0.weightPerHand == lift.weightPerHand
                }
                guard let ownBest = comparable.map(\.normalizedWeightKilograms).max() else { continue }
                let rivalBest = profileLifts.filter {
                    $0.exerciseID == lift.exerciseID &&
                    $0.repetitions == lift.repetitions && $0.equipmentType == lift.equipmentType &&
                    $0.variation == lift.variation && $0.weightPerHand == lift.weightPerHand
                }.map(\.normalizedWeightKilograms).max() ?? lift.normalizedWeightKilograms
                let gap = abs(rivalBest - ownBest) / ownBest
                if gap <= 0.20 && (closest == nil || gap < (closest?.gap ?? .infinity)) {
                    closest = (gap, lift.exerciseName)
                }
            }
            guard sameAge || sameFocus || closest != nil else { return nil }
            let reason: String
            if let closest {
                reason = "Similar \(closest.exercise)" + (sameAge ? " · Same age group" : "")
            } else {
                reason = sameAge ? "Same age group" : "Same training focus"
            }
            let score = (closest?.gap ?? 2.0) + (sameAge ? 0 : 0.25) + (sameFocus ? 0 : 0.05)
            return (profile, reason, score)
        }
        return candidates.sorted {
            if $0.score != $1.score { return $0.score < $1.score }
            return $0.profile.username.localizedStandardCompare($1.profile.username) == .orderedAscending
        }.prefix(10).map { (profile: $0.profile, reason: $0.reason) }
    }

    func searchAthletes(_ query: String, limit: Int = 20) async -> [UserProfile] {
        do {
            return try await findPublicAthletes(matching: query, limit: limit)
        } catch is CancellationError {
            return []
        } catch {
            accountMessage = userMessage(error)
            return []
        }
    }

    func findPublicAthletes(matching query: String, limit: Int = 20) async throws -> [UserProfile] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2 else { return [] }
        let userID = currentProfile.id
        let generation = remotePresentationGeneration
        guard !isTrackingRemotePresentation || canPresentRemoteData else { throw CancellationError() }
        do {
            let cards = try await serviceContainer.social.searchProfiles(query: clean, limit: limit, viewerID: userID)
            guard currentProfile.id == userID, remotePresentationGeneration == generation, !Task.isCancelled else {
                throw CancellationError()
            }
            for card in cards { profileStore.mergePublicProfileCard(card) }
            return cards.compactMap { profileStore.profile(id: $0.id) }
                .filter { $0.id != currentProfile.id && !isBlocked($0.id) }
        } catch {
            guard currentProfile.id == userID, remotePresentationGeneration == generation, !Task.isCancelled else {
                throw CancellationError()
            }
            throw error
        }
    }

    func setBlocked(_ userID: UUID, blocked: Bool) {
        guard userID != currentProfile.id else { return }
        competitionStore.invalidatePlaybackURLs()
        let usesRemotePresentation = isTrackingRemotePresentation && !isDemoMode
        if usesRemotePresentation {
            pendingBlockChanges += 1
            invalidateRemotePresentation()
        }
        Task {
            do {
                try await accountSocialStore.setBlocked(userID, blocked: blocked)
                competitionStore.invalidatePlaybackURLs()
            } catch { accountMessage = userMessage(error) }
            if usesRemotePresentation {
                pendingBlockChanges -= 1
                await verifyRemotePresentation()
            }
        }
    }

    func reportProfile(_ userID: UUID, reason: ProfileReportReason, note: String) async -> Bool {
        do {
            try await accountSocialStore.report(userID, reason: reason, note: note)
            return true
        } catch {
            accountMessage = userMessage(error)
            return false
        }
    }

    private func performAccountOperation(_ operation: @escaping @MainActor () async throws -> Void) async {
        guard beginAccountMutation() else { return }
        defer { endAccountMutation() }
        do { try await operation() }
        catch {
            accountMessage = userMessage(error)
        }
    }

    func beginAccountMutation() -> Bool {
        sessionStore.beginOperation()
    }

    func endAccountMutation() {
        sessionStore.endOperation()
    }

    func setAuthenticatedPrivacy(_ privacy: ProfilePrivacySettings) {
        authenticatedPrivacy = privacy
    }

    func userMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Lift Rivals couldn't complete that request."
    }

    var currentProfile: UserProfile { profileStore.currentProfile }
    var profiles: [UserProfile] { profileStore.profiles }
    var gyms: [Gym] { profileStore.gyms }
    var joinedGyms: [Gym] { profileStore.joinedGyms }
    var joinedGymCount: Int { profileStore.joinedGymCount }
    var canJoinAnotherGym: Bool { profileStore.canJoinAnotherGym(maximumMemberships: Self.maximumJoinedGyms) }
    var lifts: [LiftSubmission] { competitionStore.lifts }
    var pendingReviewLifts: [LiftSubmission] { competitionStore.pendingReviewLifts }
    var achievements: [Achievement] {
        achievementCatalog
    }

    var achievementUnlocks: [AchievementUnlock] {
        repository.achievementUnlocks
    }
    var competitiveStatistics: CompetitiveStatistics {
        let signature = CompetitiveStatisticsSignature(
            currentUserID: currentProfile.id,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            liftsRevision: repository.liftsRevision
        )
        if let cachedCompetitiveStatistics,
           cachedCompetitiveStatisticsSignature == signature {
            return cachedCompetitiveStatistics
        }
        let statistics = repository.computedStatistics()
        cachedCompetitiveStatistics = statistics
        cachedCompetitiveStatisticsSignature = signature
        return statistics
    }
    var notifications: [NotificationItem] { notificationStore.notifications }
    var sortedNotifications: [NotificationItem] { notificationStore.sortedNotifications }
    var unreadNotificationCount: Int { notificationStore.unreadCount }
    var isRefreshingNotifications: Bool { notificationStore.isRefreshing }
    var hasLoadedNotifications: Bool { notificationStore.hasLoaded }
    var notificationRefreshError: String? { notificationStore.refreshError }
    var workoutPlans: [WorkoutPlan] { repository.workoutPlans }
    var workoutPhases: [WorkoutPhase] { repository.workoutPhases }
    var workoutWeeks: [WorkoutWeek] { repository.workoutWeeks }
    var workoutSessions: [WorkoutSession] { repository.workoutSessions }
    var workoutPrescriptions: [WorkoutExercisePrescription] { repository.workoutPrescriptions }
    var workoutSetLogs: [WorkoutSetLog] { repository.workoutSetLogs }
    var workoutSetLogsRevision: Int { repository.workoutSetLogsRevision }
    var completedWorkoutsRevision: Int { repository.completedWorkoutsRevision }
    var workoutFeedback: [WorkoutFeedback] { repository.workoutFeedback }
    var customTrainingExercises: [TrainingExerciseCatalogItem] { exerciseLibraryStore.customExercises }
    var trainingExerciseLibrary: [TrainingExerciseCatalogItem] { exerciseLibraryStore.exercises }
    var workoutEntries: [WorkoutExerciseEntry] { repository.workoutEntries }
    var bodyweightEntries: [BodyweightEntry] { trainingProgressStore.bodyweightEntries }

    private var achievementCatalog: [Achievement] {
        repository.achievements.isEmpty ? MockData.achievements : repository.achievements
    }
    var strainEntries: [StrainEntry] { trainingProgressStore.strainEntries }
    var injuryEntries: [InjuryEntry] { trainingProgressStore.injuryEntries }
    var activeWorkout: ActiveWorkoutState? { activeWorkoutStore.workout }
    var activeWorkoutDisplayState: ActiveWorkoutDisplayState { activeWorkoutStore.displayState }
    var completedWorkouts: [CompletedWorkout] { trainingProgressStore.completedWorkouts }
    var strengthTierSummary: StrengthTierSummary {
        trainingProgressStore.strengthTierSummary(
            including: competitionStore.strengthPerformances
        )
    }
    func strengthTierSummary(including performances: [StrengthLiftPerformance]) -> StrengthTierSummary {
        trainingProgressStore.strengthTierSummary(including: performances)
    }
    func persistLocalWorkoutSnapshot() {
        repository.persistWorkoutSnapshot()
    }
    func persistLocalWorkoutSnapshotIfChanged() {
        repository.persistWorkoutSnapshotIfChanged()
    }
    var pendingWorkoutPRSubmissions: [PendingWorkoutPRSubmission] { workoutPRSubmissionStore.pendingSubmissions }
    var workoutPreferences: WorkoutPreferences { workoutPRSubmissionStore.preferences }
    var workoutProgramTemplates: [WorkoutProgramTemplate] { WorkoutProgramCatalog.templates }
    var workoutPlanProgressionSettings: [WorkoutPlanProgressionSettings] { repository.workoutPlanProgressionSettings }
    var gymRequests: [GymRequest] { repository.gymRequests }

    func requestGym(name: String, city: String, state: String, note: String) {
        repository.gymRequests.append(GymRequest(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            city: city.trimmingCharacters(in: .whitespacesAndNewlines),
            state: state.trimmingCharacters(in: .whitespacesAndNewlines),
            createdBy: currentProfile.id,
            status: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Pending" : "Pending: \(note.trimmingCharacters(in: .whitespacesAndNewlines))",
            createdAt: .now
        ))
        repository.scheduleWorkoutSnapshotPersistence()
    }

    func isGymJoined(_ gym: Gym) -> Bool {
        profileStore.isGymJoined(gym.id)
    }

    func isGymJoined(_ gymID: UUID) -> Bool {
        profileStore.isGymJoined(gymID)
    }

    func isPrimaryGym(_ gym: Gym) -> Bool {
        profileStore.isPrimaryGym(gym.id)
    }

    func joinGymForLift(_ gym: Gym) async -> Bool {
        do {
            let joined = try await accountSocialStore.ensureGymJoined(
                gym,
                maximumMemberships: Self.maximumJoinedGyms,
                authenticated: isAuthenticated
            )
            joined ? Haptics.success() : Haptics.warning()
            return joined
        } catch {
            accountMessage = userMessage(error)
            Haptics.warning()
            return false
        }
    }

    @discardableResult
    func joinGym(_ gym: Gym) -> Bool {
        if isAuthenticated {
            Task {
                do {
                    _ = try await accountSocialStore.ensureGymJoined(
                        gym,
                        maximumMemberships: Self.maximumJoinedGyms,
                        authenticated: true
                    )
                    Haptics.success()
                } catch {
                    accountMessage = userMessage(error)
                    Haptics.warning()
                }
            }
            return true
        }
        let joined = profileStore.joinGym(gym, maximumMemberships: Self.maximumJoinedGyms)
        if joined {
            Haptics.success()
        } else {
            Haptics.warning()
        }
        return joined
    }

    func leaveGym(_ gym: Gym) {
        if isAuthenticated {
            Task {
                do {
                    try await accountSocialStore.leaveGym(gym, authenticated: true)
                    Haptics.light()
                } catch {
                    accountMessage = userMessage(error)
                    Haptics.warning()
                }
            }
            return
        }
        profileStore.leaveGym(gym)
        Haptics.light()
    }

    func setPrimaryGym(_ gym: Gym) {
        if isAuthenticated {
            Task {
                do {
                    try await accountSocialStore.setPrimaryGym(gym, authenticated: true)
                    Haptics.success()
                } catch {
                    accountMessage = userMessage(error)
                    Haptics.warning()
                }
            }
        } else {
            profileStore.setPrimaryGym(gym)
            Haptics.success()
        }
    }

    func openNotification(id: UUID, generation: UUID?) {
        guard let item = notificationStore.currentNotification(id: id, generation: generation) else { return }
        let destination = item.destination
        openNotificationDestination(destination) { [weak self] in
            self?.notificationStore.currentNotification(id: id, generation: generation)?.destination == destination
        }
    }

    func openNotificationDestination(_ destination: NotificationDestination) {
        openNotificationDestination(destination, inboxIsCurrent: { true })
    }

    private func openNotificationDestination(
        _ destination: NotificationDestination,
        inboxIsCurrent: @escaping @MainActor () -> Bool
    ) {
        let ownerID = currentProfile.id
        let accountGeneration = sessionStore.accountGeneration
        let presentationGeneration = remotePresentationGeneration
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return !Task.isCancelled && canPresentRemoteData
                && (!isTrackingRemotePresentation || isRemotePresentationActive)
                && currentProfile.id == ownerID && sessionStore.accountGeneration == accountGeneration
                && remotePresentationGeneration == presentationGeneration && inboxIsCurrent()
        }
        guard isCurrent() else { return }
        if let message = notificationDestinationError(destination) {
            notificationNavigationMessage = message
            return
        }
        openNotificationRoute(notificationStore.route(for: destination), ownerID: ownerID, isCurrent: isCurrent)
    }

    private func notificationDestinationError(_ destination: NotificationDestination) -> String? {
        if destination.kind == .unsupported { return "This notification destination is not available in this app version." }
        if destination.kind == .forumPost && destination.targetID == nil { return "This discussion is no longer available." }
        return nil
    }

    private func openNotificationRoute(
        _ route: NotificationRoute, ownerID: UUID, isCurrent: @escaping @MainActor () -> Bool
    ) {
        notificationDestinationTask?.cancel()
        notificationDestinationTask = nil
        notificationDestinationLoading = false
        notificationNavigationMessage = nil
        clearPendingForumNotification()
        switch route {
        case .friendRequests:
            router.sheet = .friendRequests
        case .leaderboard(let filters):
            competitionStore.requestFocus(filters: filters)
            selectedTab = 1
        case .profile(let targetID):
            guard let targetID else {
                notificationNavigationMessage = "This profile is no longer available."
                break
            }
            if targetID == ownerID {
                selectedProfile = currentProfile
                selectedTab = AppTab.profile.rawValue
            } else if isDemoMode, let profile = profileStore.profile(id: targetID) {
                selectedProfile = profile
                selectedTab = AppTab.profile.rawValue
            } else {
                notificationDestinationLoading = true
                notificationDestinationTask = Task { [weak self] in
                    guard let self else { return }
                    defer { if !Task.isCancelled { notificationDestinationLoading = false } }
                    guard isCurrent() else { return }
                    do {
                        let profile = try await profileStore.publicProfile(userID: targetID)
                        guard isCurrent() else { return }
                        if let profile {
                            selectedProfile = profile
                            selectedTab = AppTab.profile.rawValue
                        } else {
                            notificationNavigationMessage = "This profile is no longer available."
                        }
                    } catch {
                        guard isCurrent() else { return }
                        notificationNavigationMessage = "Could not open this profile. Check your connection and try again."
                    }
                }
            }
        case .gym(let targetID):
            guard let targetID else {
                notificationNavigationMessage = "This gym is no longer available."
                break
            }
            if isDemoMode, let gym = gyms.first(where: { $0.id == targetID }) {
                selectedGym = gym
                router.selectedTab = .home
            } else {
                notificationDestinationLoading = true
                notificationDestinationTask = Task { [weak self] in
                    guard let self else { return }
                    defer { if !Task.isCancelled { notificationDestinationLoading = false } }
                    guard isCurrent() else { return }
                    do {
                        let gym = try await serviceContainer.gyms.gyms(viewerID: ownerID).first { $0.id == targetID }
                        guard isCurrent() else { return }
                        if let gym {
                            selectedGym = gym
                            router.selectedTab = .home
                        } else {
                            notificationNavigationMessage = "This gym is no longer available."
                        }
                    } catch {
                        guard isCurrent() else { return }
                        notificationNavigationMessage = "Could not open this gym. Check your connection and try again."
                    }
                }
            }
        case .tracker(let section):
            trainingTrackerStartOnProgress = section == .progress
            requestedTrackerSegment = section.rawValue
            selectedTab = 2
        case .activeWorkout:
            if activeWorkout != nil {
                router.cover = .activeWorkout
            } else {
                requestedTrackerSegment = TrackerSection.today.rawValue
                router.selectedTab = .track
            }
        case .forumPost(let postID, let commentID):
            notificationDestinationLoading = true
            notificationDestinationTask = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { notificationDestinationLoading = false } }
                guard isCurrent() else { return }
                do {
                    let thread = try await forumStore.thread(postID: postID, viewerID: ownerID)
                    guard isCurrent() else { return }
                    guard let thread, thread.post.id == postID else {
                        notificationNavigationMessage = "This discussion is no longer available."
                        return
                    }
                    pendingForumNotification = (thread.post, isCurrent)
                    router.forumCommentToOpen = commentID
                    router.forumPostToOpen = postID
                    router.selectedTab = .forum
                } catch {
                    guard isCurrent() else { return }
                    notificationNavigationMessage = "Could not open this discussion. Check your connection and try again."
                }
            }
        case .home:
            selectedTab = 0
        }
        Haptics.light()
    }

    func consumeForumNotification(postID: UUID, commentID: UUID?) -> ForumPost? {
        guard router.forumPostToOpen == postID, router.forumCommentToOpen == commentID else { return nil }
        defer { clearPendingForumNotification() }
        guard let pending = pendingForumNotification, pending.post.id == postID, pending.isCurrent() else { return nil }
        return pending.post
    }

    private func clearPendingForumNotification() {
        pendingForumNotification = nil
        router.forumPostToOpen = nil
        router.forumCommentToOpen = nil
    }

    var currentUserLifts: [LiftSubmission] {
        competitionStore.currentUserLifts
    }

    var bestStrengthLifts: [String: LiftSubmission] {
        competitionStore.bestStrengthLifts
    }

    var selectedWorkoutPlan: WorkoutPlan? {
        programStore.plan(id: selectedWorkoutPlanID)
    }

    var selectedPlanWeeks: [WorkoutWeek] {
        programStore.weeks(planID: selectedWorkoutPlanID)
    }

    var currentSelectedProgramWeek: WorkoutWeek? {
        if selectedPlanIsFlexible {
            let readyWeekID = availableFlexibleWorkoutSessions.first?.weekID
            return selectedPlanWeeks.first { $0.id == readyWeekID } ?? selectedPlanWeeks.last
        }
        return programStore.currentWeek(planID: selectedWorkoutPlanID)
    }

}

extension AppState {
    func exerciseProgressPoints(for exerciseID: String) -> [ExerciseProgressPoint] {
        trainingProgressStore.exerciseProgressPoints(
            for: exerciseID,
            preferredUnit: currentProfile.preferredUnit
        )
    }

    func exerciseHistory(for exerciseID: String, setupFilter: ExerciseHistorySetupFilter = .all) -> [ExerciseHistoryEntry] {
        trainingProgressStore.exerciseHistory(for: exerciseID, setupFilter: setupFilter)
    }

    func exerciseRecords(for exerciseID: String, setupFilter: ExerciseHistorySetupFilter = .all) -> ExerciseRecords {
        trainingProgressStore.exerciseRecords(for: exerciseID, setupFilter: setupFilter)
    }

    var plateauInsights: [PlateauInsight] {
        trainingProgressStore.plateauInsights
    }

    var strengthAttentionInsights: [TrainingAttentionInsight] {
        let activePlan = workoutPlans.first(where: { $0.isActive })
        let weekIDs = Set(workoutWeeks.filter { $0.planID == activePlan?.id }.map(\.id))
        let sessionIDs = Set(workoutSessions.filter { weekIDs.contains($0.weekID) }.map(\.id))
        let catalogByID = Dictionary(trainingExerciseLibrary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let plannedRankingExerciseIDs = Set(workoutPrescriptions.filter { sessionIDs.contains($0.sessionID) }.compactMap { prescription in
            catalogByID[prescription.exerciseID]?.rankingExerciseID
        })
        return trainingProgressStore.strengthAttentionInsights(
            summary: strengthTierSummary,
            activePlanExerciseIDs: activePlan == nil ? nil : plannedRankingExerciseIDs,
            trainingFocus: currentProfile.trainingFocus
        )
    }

    func recoverySummaries(referenceDate: Date = .now) -> [TrainingRecoverySummary] {
        trainingProgressStore.recoverySummaries(referenceDate: referenceDate)
    }

    func previousComparableWorkout(for summary: WorkoutSummary) -> CompletedWorkout? {
        trainingProgressStore.previousComparableWorkout(
            sessionID: summary.sessionID,
            workoutName: summary.workoutName
        )
    }
}

@MainActor
enum Haptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func light() {
        lightGenerator.impactOccurred()
        lightGenerator.prepare()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    static func warning() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }
}

private struct CompetitiveStatisticsSignature: Equatable {
    let currentUserID: UUID
    let completedWorkoutsRevision: Int
    let liftsRevision: Int
}
