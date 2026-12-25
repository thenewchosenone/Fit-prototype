import Foundation

@MainActor
protocol AuthenticationService {
    var isConfigured: Bool { get }
    var isDemoMode: Bool { get }
    func restoreSession() async throws -> AccountSession?
    func verifiedViewerID() async throws -> UUID?
    func signInAnonymously() async throws -> AccountSession
    func addEmailToGuestAccount(email: String, password: String) async throws -> AccountSession
    func signUp(email: String, password: String) async throws -> AccountSession
    func resendConfirmation(email: String) async throws
    func signIn(email: String, password: String) async throws -> AccountSession
    func requestPasswordReset(email: String) async throws
    func handleAuthCallback(_ url: URL) async throws -> AccountSession
    func updatePassword(_ password: String) async throws
    func signInWithApple(identityToken: String, nonce: String) async throws -> AccountSession
#if DEBUG
    func signInDemo() async throws -> UserProfile
#endif
    func signOut() async throws
}

@MainActor
protocol ProfileService {
    func currentProfile() async throws -> UserProfile
    func updateProfile(_ profile: UserProfile) async throws -> UserProfile
    func authenticatedProfile() async throws -> AuthenticatedProfile
    func saveSettings(_ settings: ProfileSettingsSnapshot, expected: ProfileSettingsSnapshot) async throws -> AuthenticatedProfile
    func saveProfile(_ draft: ProfileDraft) async throws -> AuthenticatedProfile
    func strengthGoalTargets() async throws -> [String: Double]?
    func saveStrengthGoalTargets(_ targets: [String: Double]) async throws
    func saveTrainingGoals(_ goalIDs: [String]) async throws
    func changeUsername(currentUsername: String, newUsername: String) async throws -> String
    func hasPublicProfileLink(userID: UUID, viewerID: UUID) async throws -> Bool
    func profileCard(userID: UUID, viewerID: UUID?) async throws -> PublicProfileCard
    func sharedWorkoutStats(userID: UUID) async throws -> SharedWorkoutStats?
    func recordFriendWorkoutStart(workoutID: UUID, ownerID: UUID) async throws
    func recordFriendTopLift(liftID: UUID) async throws
    func friendTrainingActivity() async throws -> [FriendTrainingActivity]
    func uploadProfileAvatar(avatarPath: String, fullImageURL: URL, thumbnailURL: URL) async throws -> String
    func downloadProfileAvatar(avatarPath: String) async throws -> ProfileAvatarDownload?
    func removeProfileAvatar(avatarPath: String?) async throws
    func fetchBodyweightHistory(ownerID: UUID) async throws -> BodyweightHistorySnapshot
    func saveBodyweightEntry(_ entry: BodyweightEntry, original: BodyweightEntry?, ownerID: UUID) async throws
    func deleteBodyweightEntry(id: UUID, ownerID: UUID) async throws
    func waistMeasurements(ownerID: UUID) async throws -> [WaistMeasurement]
    func saveWaistMeasurement(_ measurement: WaistMeasurement, original: WaistMeasurement?, ownerID: UUID) async throws
    func deleteWaistMeasurement(_ original: WaistMeasurement, ownerID: UUID) async throws
}

struct BodyweightHistorySnapshot {
    let entries: [BodyweightEntry]
    let currentPounds: Double?
}

enum BodyweightCheckInConflict: LocalizedError, Equatable {
    case changed
    case unavailable

    var errorDescription: String? {
        switch self {
        case .changed: return "This measurement changed on another device. Review the latest entry before saving again."
        case .unavailable: return "This measurement is no longer available. Your draft is still open."
        }
    }
}

enum WaistMeasurementConflict: LocalizedError, Equatable {
    case changed
    case dateOccupied

    var errorDescription: String? {
        switch self {
        case .changed: "This entry changed or was removed on another device. Your draft is still open. Review the current entry before trying again."
        case .dateOccupied: "There’s already a waist measurement on this date. Choose a different date or edit the saved entry."
        }
    }
}

struct ProfileAvatarDownload: Equatable {
    var fullImageData: Data
    var thumbnailData: Data?
}

@MainActor
protocol LocationService {
    func searchCities(countryCode: String, region: String, query: String, limit: Int) async throws -> [LocationCitySuggestion]
}

@MainActor
protocol LiftService {
    func publishWorkoutPR(
        _ candidate: WorkoutPRCandidate, submissionID: UUID, ownerID: UUID, submission: LiftSubmission?,
        expectedCurrentAssetID: UUID?
    ) async throws -> LiftSubmission
    func submissions() async throws -> [LiftSubmission]
    func submissions(viewerID: UUID) async throws -> [LiftSubmission]
    func comparisonRecords(with userID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool)
    func comparisonRecords(with userID: UUID, viewerID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool)
    func headToHeadComparison(targetID: UUID, viewerID: UUID, viewerIsFirst: Bool, settings: SavedComparisonSettings?) async throws
        -> (lifts: [LiftSubmission], workoutSetsShared: Bool)
    func rivalComparison(firstID: UUID, secondID: UUID, viewerID: UUID) async throws -> [RivalComparisonRecord]
    func savedComparisons(viewerID: UUID, after: UUID?) async throws -> SavedComparisonPage
    func savedComparison(viewerID: UUID, targetID: UUID) async throws -> SavedComparisonBookmark
    func updateSavedComparison(
        viewerID: UUID, targetID: UUID, revision: String, settings: SavedComparisonSettings?
    ) async throws
    func submissions(forUserID userID: UUID) async throws -> [LiftSubmission]
    func submissions(forUserID userID: UUID, viewerID: UUID) async throws -> [LiftSubmission]
    func submission(id: UUID, ownerID: UUID, viewerID: UUID) async throws -> LiftSubmission?
    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission
    func removeSubmission(id: UUID) async throws
    func vote(liftID: UUID, vote: LiftVoteValue?) async throws
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws
}

@MainActor
protocol LeaderboardService {
    func monthlySeason(viewerID: UUID) async throws -> RivalSeason
    func entries(filters: LeaderboardFilters, verifiedOnly: Bool) async throws -> [LeaderboardEntry]
    func entries(filters: LeaderboardFilters, verifiedOnly: Bool, viewerID: UUID) async throws -> [LeaderboardEntry]
    func verifiedTotalStandings(viewerID: UUID) async throws -> [CompeteStanding]
}

@MainActor
protocol GymService {
    func gyms() async throws -> [Gym]
    func memberships() async throws -> [GymMembershipRecord]
    func gyms(viewerID: UUID) async throws -> [Gym]
    func memberships(viewerID: UUID) async throws -> [GymMembershipRecord]
}

extension LeaderboardService {
    func monthlySeason(viewerID: UUID) async throws -> RivalSeason {
        throw LiftRankServiceError.configurationMissing
    }

    func entries(filters: LeaderboardFilters, verifiedOnly: Bool, viewerID: UUID) async throws -> [LeaderboardEntry] {
        try await entries(filters: filters, verifiedOnly: verifiedOnly)
    }

    func verifiedTotalStandings(viewerID: UUID) async throws -> [CompeteStanding] {
        try await entries(filters: .init(exerciseID: nil), verifiedOnly: true, viewerID: viewerID).map {
            .init(id: $0.profile.id, name: $0.profile.displayName, rank: $0.rank, totalKilograms: $0.score)
        }
    }
}

extension GymService {
    func gyms(viewerID: UUID) async throws -> [Gym] { try await gyms() }
    func memberships(viewerID: UUID) async throws -> [GymMembershipRecord] {
        try await memberships().filter { $0.userID == viewerID }
    }
}

@MainActor
protocol SocialService {
    func friendRequests() async throws -> [FriendRequest]
    func requestFriendship(userID: UUID) async throws
    func respondToFriendship(id: UUID, accept: Bool) async throws
    func searchProfiles(query: String, limit: Int) async throws -> [PublicProfileCard]
    func report(userID: UUID, reason: ProfileReportReason, note: String) async throws
    func block(userID: UUID) async throws
    func unblock(userID: UUID) async throws
    func blocks() async throws -> [UserBlockRecord]
    func friendRequests(viewerID: UUID) async throws -> [FriendRequest]
    func searchProfiles(query: String, limit: Int, viewerID: UUID) async throws -> [PublicProfileCard]
    func blocks(viewerID: UUID) async throws -> [UserBlockRecord]
}

struct ForumCommunity: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let slug: String
    let name: String
    let summary: String
    let details: String
    let category: String
    let visibility: String
    let accentHex: String
}

struct ForumPost: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let communityID: UUID?
    let gymID: UUID?
    let authorID: UUID?
    let kind: String
    let title: String
    let body: String
    let tag: String?
    let liftID: UUID?
    let isPinned: Bool
    let isLocked: Bool
    let createdAt: Date
    var voteCount: Int
    let commentCount: Int
    var currentUserVote: Int?
    let attachments: [ForumAttachment]
    let mediaReviewedAt: Date?

    init(id: UUID, communityID: UUID?, gymID: UUID?, authorID: UUID?, kind: String, title: String, body: String, tag: String?, liftID: UUID?, isPinned: Bool, isLocked: Bool, createdAt: Date, voteCount: Int = 0, commentCount: Int = 0, currentUserVote: Int? = nil, attachments: [ForumAttachment] = [], mediaReviewedAt: Date? = nil) {
        self.id = id
        self.communityID = communityID
        self.gymID = gymID
        self.authorID = authorID
        self.kind = kind
        self.title = title
        self.body = body
        self.tag = tag
        self.liftID = liftID
        self.isPinned = isPinned
        self.isLocked = isLocked
        self.createdAt = createdAt
        self.voteCount = voteCount
        self.commentCount = commentCount
        self.currentUserVote = currentUserVote
        self.attachments = attachments
        self.mediaReviewedAt = mediaReviewedAt
    }
}

struct ForumSearchCursor: Codable, Equatable, Sendable {
    let scope: String
    let asOf: String
    let createdAt: String
    let id: UUID
    let pin: Int
    let metric: Int64
    let orderHash: String?

    enum CodingKeys: String, CodingKey {
        case scope, id, pin, metric
        case asOf = "as_of"
        case createdAt = "created_at"
        case orderHash = "order_hash"
    }
}

struct ForumSearchPage: Equatable, Sendable {
    let posts: [ForumPost]
    let nextCursor: ForumSearchCursor?
    let restartRequired: Bool
}

struct ForumComment: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let postID: UUID
    let authorID: UUID?
    let parentCommentID: UUID?
    let body: String
    let createdAt: Date
    let voteCount: Int
    let currentUserVote: Int?

    init(id: UUID, postID: UUID, authorID: UUID?, parentCommentID: UUID?, body: String, createdAt: Date, voteCount: Int = 0, currentUserVote: Int? = nil) {
        self.id = id
        self.postID = postID
        self.authorID = authorID
        self.parentCommentID = parentCommentID
        self.body = body
        self.createdAt = createdAt
        self.voteCount = voteCount
        self.currentUserVote = currentUserVote
    }
}

struct ForumThread: Equatable, Sendable {
    var post: ForumPost
    let comments: [ForumComment]
    var isWatching: Bool = false
}

struct ForumAttachment: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case photo, video }
    let kind: Kind
    let storagePath: String
    var id: String { storagePath }

    enum CodingKeys: String, CodingKey {
        case kind
        case storagePath = "storage_path"
    }
}

struct ForumMediaDraft: Equatable, Sendable {
    let kind: ForumAttachment.Kind
    let fileURL: URL
    var contentType: String { kind == .photo ? "image/jpeg" : "video/mp4" }
}

struct ForumPostDraft: Sendable {
    let id: UUID
    let communityID: UUID
    let kind: String
    let title: String
    let body: String
    let tag: String?
    let liftID: UUID?
    let media: ForumMediaDraft?

    init(id: UUID = UUID(), communityID: UUID, kind: String, title: String, body: String, tag: String?, liftID: UUID?, media: ForumMediaDraft? = nil) {
        self.id = id
        self.communityID = communityID
        self.kind = kind
        self.title = title
        self.body = body
        self.tag = tag
        self.liftID = liftID
        self.media = media
    }
}

struct ForumReport: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let communityID: UUID?
    let targetType: String
    let targetID: UUID
    let reason: String
    let note: String
    let createdAt: Date
}

struct FollowingFeedEvent: Identifiable, Equatable, Sendable {
    enum Source: String, Decodable, Sendable {
        case discussion = "forum_post"
        case lift = "lift_submission"
        case workoutShare = "workout_share"
    }

    enum Audience: String, Decodable, Sendable {
        case community, `public`, friends, gym
    }

    enum Proof: String, Decodable, Sendable {
        case videoBacked = "video_backed"
        case selfReported = "self_reported"
        case unknown
    }

    enum Destination: Equatable, Sendable {
        case discussion(UUID)
        case lift(UUID)
        case athlete(UUID)
    }

    let id: String
    let source: Source
    let actorID: UUID
    let actorName: String
    let occurredAt: Date
    let audience: Audience
    let communityID: UUID?
    let title: String
    let destination: Destination
    let proof: Proof?
}

struct FollowingFeedCursor: Codable, Equatable, Sendable {
    let scope: String
    let asOf: String
    let occurredAt: String
    let id: String

    enum CodingKeys: String, CodingKey {
        case scope, id
        case asOf = "as_of"
        case occurredAt = "occurred_at"
    }
}

struct FollowingFeedPage: Equatable, Sendable {
    let items: [FollowingFeedEvent]
    let nextCursor: FollowingFeedCursor?
    let restartRequired: Bool
}

enum FollowingFeedUnavailable: Error {
    case readerMissing
}

@MainActor
protocol ForumService {
    func search(query: String, communityID: UUID?, feed: String, sort: String,
                cursor: ForumSearchCursor?, viewerID: UUID) async throws -> ForumSearchPage?
    func followingFeed(viewerID: UUID, cursor: FollowingFeedCursor?) async throws -> FollowingFeedPage
    func communities() async throws -> [ForumCommunity]
    func directory(viewerID: UUID) async throws -> (communities: [ForumCommunity], statuses: [UUID: String])
    func joinedCommunityIDs() async throws -> [UUID]
    func communityMembershipStatuses() async throws -> [UUID: String]
    func watchedPosts(limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost]
    func posts(communityID: UUID?, limit: Int, offset: Int) async throws -> [ForumPost]
    func posts(communityID: UUID?, limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost]
    func thread(postID: UUID) async throws -> ForumThread?
    func thread(postID: UUID, viewerID: UUID) async throws -> ForumThread?
    func join(communityID: UUID, requestNote: String) async throws -> String
    func leave(communityID: UUID) async throws
    func setMembership(communityID: UUID, joined: Bool, viewerID: UUID) async throws -> String
    func createPost(_ draft: ForumPostDraft) async throws -> ForumPost
    func mediaURL(for attachment: ForumAttachment) async throws -> URL
    func createComment(postID: UUID, body: String, parentCommentID: UUID?) async throws -> ForumComment
    func updatePost(postID: UUID, title: String, body: String) async throws -> ForumPost
    func updateComment(commentID: UUID, body: String) async throws -> ForumComment
    func deletePost(postID: UUID) async throws
    func deleteComment(commentID: UUID) async throws
    func vote(postID: UUID, value: Int?) async throws
    func vote(commentID: UUID, value: Int?) async throws
    func watch(postID: UUID, watched: Bool) async throws
    func report(targetType: String, targetID: UUID, communityID: UUID?, reason: String, note: String) async throws
    func reports() async throws -> [ForumReport]
    func isAdministrator() async throws -> Bool
    func moderate(postID: UUID, action: String, reason: String) async throws
}

extension ForumService {
    func search(query: String, communityID: UUID?, feed: String, sort: String,
                cursor: ForumSearchCursor?, viewerID: UUID) async throws -> ForumSearchPage? { nil }

    func followingFeed(viewerID: UUID, cursor: FollowingFeedCursor?) async throws -> FollowingFeedPage {
        throw FollowingFeedUnavailable.readerMissing
    }

    func directory(viewerID: UUID) async throws -> (communities: [ForumCommunity], statuses: [UUID: String]) {
        try await (communities(), communityMembershipStatuses())
    }

    func posts(communityID: UUID?, limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost] {
        try await posts(communityID: communityID, limit: limit, offset: offset)
    }

    func setMembership(communityID: UUID, joined: Bool, viewerID: UUID) async throws -> String {
        if joined { return try await join(communityID: communityID, requestNote: "") }
        try await leave(communityID: communityID)
        return "Left"
    }

    func thread(postID: UUID, viewerID: UUID) async throws -> ForumThread? {
        try await thread(postID: postID)
    }
}

@MainActor
protocol GymMembershipService {
    func join(_ gym: Gym, maximumMemberships: Int) async throws -> Bool
    func leave(_ gym: Gym) async throws
    func setPrimary(_ gym: Gym) async throws
}

@MainActor
protocol ExerciseCatalogService {
    func activeExercises() async throws -> [CatalogExercise]
    func resolve(identifier: String) async throws -> CatalogExercise?
}

@MainActor
protocol VerificationService {
    func pendingSubmissions() async throws -> [LiftSubmission]
    func updateVerification(for lift: LiftSubmission, status: VerificationStatus, note: String?) async throws -> LiftSubmission
    func moderate(liftID: UUID, decision: LiftModeratorDecision, note: String) async throws -> LiftSubmission
}

@MainActor
protocol MediaUploadService {
    func stageLiftVideo(localURL: URL, for submission: LiftSubmission, workoutPR: WorkoutPRCandidate?) async throws
    func stagedLiftVideo(ownerID: UUID, liftID: UUID) throws -> StagedLiftVideo?
    func confirmStagedLiftVideo(ownerID: UUID, liftID: UUID) throws
    func uploadLiftVideo(localURL: URL, liftID: UUID, ownerID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> LiftMediaAsset
    func pendingLiftVideos(ownerID: UUID) -> [PendingLiftVideo]
    func stagedWorkoutPRVideos(ownerID: UUID) -> [StagedWorkoutPRVideo]
    func clearLiftVideoRecovery(ownerID: UUID, liftID: UUID?)
    func resumeLiftVideo(localURL: URL?, liftID: UUID, ownerID: UUID, currentAssetID: UUID?, progress: @escaping @Sendable (Double) -> Void) async throws -> LiftMediaAsset
    func signedPlaybackURL(assetID: UUID) async throws -> URL
    func signedPlaybackURL(assetID: UUID, viewerID: UUID) async throws -> URL
}

struct PendingLiftVideo: Identifiable {
    let id: UUID
    let createdAt: Date
}

struct StagedLiftVideo {
    let submission: LiftSubmission
    let liftWasConfirmed: Bool
    var workoutPR: WorkoutPRCandidate? = nil
    var attemptedAssetID: UUID? = nil
}

struct StagedWorkoutPRVideo {
    let liftID: UUID
    let candidate: WorkoutPRCandidate
    let createdAt: Date
    let liftWasConfirmed: Bool
    let videoWasConfirmed: Bool
}

extension MediaUploadService {
    func stageLiftVideo(localURL: URL, for submission: LiftSubmission, workoutPR: WorkoutPRCandidate?) async throws {}
    func stagedLiftVideo(ownerID: UUID, liftID: UUID) throws -> StagedLiftVideo? { nil }
    func confirmStagedLiftVideo(ownerID: UUID, liftID: UUID) throws {}
    func pendingLiftVideos(ownerID: UUID) -> [PendingLiftVideo] { [] }
    func stagedWorkoutPRVideos(ownerID: UUID) -> [StagedWorkoutPRVideo] { [] }
    func clearLiftVideoRecovery(ownerID: UUID, liftID: UUID?) {}

    func resumeLiftVideo(localURL: URL?, liftID: UUID, ownerID: UUID, currentAssetID: UUID?, progress: @escaping @Sendable (Double) -> Void) async throws -> LiftMediaAsset {
        guard currentAssetID == nil else { throw LiftVideoAttachmentError.alreadyAttached }
        guard let localURL else { throw LiftVideoAttachmentError.attemptUnavailable }
        return try await uploadLiftVideo(localURL: localURL, liftID: liftID, ownerID: ownerID, progress: progress)
    }
}

@MainActor
protocol NotificationService {
    func notifications(ownerID: UUID) async throws -> [NotificationItem]
    func markRead(notificationID: UUID, ownerID: UUID) async throws
    func registerDevice(_ registration: PushDeviceRegistration) async throws
    func revokeDevice(deviceID: String, ownerID: UUID) async throws
}

@MainActor
protocol WorkoutSyncService {
    func publicWorkoutSummaries(for userID: UUID) async throws -> [PublicWorkoutSummary]
    func ownWorkoutShares(workoutIDs: [UUID], ownerID: UUID) async throws -> [UUID: WorkoutShareBaseline]
    func setWorkoutSharing(
        audience: WorkoutShareAudience, title: String, detail: String, baseline: WorkoutShareBaseline, ownerID: UUID
    ) async throws -> WorkoutShareBaseline
    func profileSharedWorkouts(
        ownerID: UUID, viewerID: UUID, before: SharedWorkoutCursor?, limit: Int, workoutID: UUID?, publicPreview: Bool
    ) async throws -> SharedWorkoutPage
    func profileCompletedLifts(
        ownerID: UUID, viewerID: UUID, before: CompletedLiftCursor?, publicPreview: Bool
    ) async throws -> CompletedLiftPage
    func setCompletedLiftPrivacy(_ isPrivate: Bool, baseline: CompletedLiftRecord, ownerID: UUID) async throws -> Bool
    func setPublishCompletedLifts(_ enabled: Bool, baseline: CompletedLiftPage, ownerID: UUID) async throws -> Bool
    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument]
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID>
    func deleteDuplicatePlan(_ document: WorkoutPlanDocument) async throws -> Bool
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot]
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID>
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws
}

@MainActor
protocol AnalyticsService {
    func track(_ event: AnalyticsEventRecord) async
}

@MainActor
protocol LegalAcceptanceService {
    func acceptances() async throws -> [LegalAcceptanceRecord]
    func accept(documents: [LegalDocument]) async throws
}

@MainActor
protocol AccountDeletionService {
    /// Returns only after deletion of the captured owner is confirmed.
    func deleteAccount(ownerID: UUID, appleAuthorizationCode: String?) async throws
}

// Additive defaults keep lightweight previews and focused test doubles source
// compatible while production implementations override every launch method.
extension AuthenticationService {
    func verifiedViewerID() async throws -> UUID? { try await restoreSession()?.userID }
    func signInAnonymously() async throws -> AccountSession { throw LiftRankServiceError.configurationMissing }
    func addEmailToGuestAccount(email: String, password: String) async throws -> AccountSession { throw LiftRankServiceError.configurationMissing }
    func resendConfirmation(email: String) async throws { throw LiftRankServiceError.configurationMissing }
    func handleAuthCallback(_ url: URL) async throws -> AccountSession { throw LiftRankServiceError.configurationMissing }
    func updatePassword(_ password: String) async throws { throw LiftRankServiceError.configurationMissing }
    func signInWithApple(identityToken: String, nonce: String) async throws -> AccountSession { throw LiftRankServiceError.configurationMissing }
}
extension LiftService {
    func publishWorkoutPR(
        _ candidate: WorkoutPRCandidate, submissionID: UUID, ownerID: UUID, submission: LiftSubmission?,
        expectedCurrentAssetID: UUID?
    ) async throws -> LiftSubmission {
        throw LiftRankServiceError.configurationMissing
    }

    func headToHeadComparison(targetID: UUID, viewerID: UUID, viewerIsFirst: Bool, settings: SavedComparisonSettings?) async throws
        -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        guard settings?.rangeStartUTC == nil, settings?.rangeEndUTC == nil else {
            throw LiftRankServiceError.server("Comparisons with a date range are unavailable.")
        }
        return try await comparisonRecords(with: targetID, viewerID: viewerID)
    }
    func rivalComparison(firstID: UUID, secondID: UUID, viewerID: UUID) async throws -> [RivalComparisonRecord] {
        throw LiftRankServiceError.configurationMissing
    }
    func savedComparisons(viewerID: UUID, after: UUID?) async throws -> SavedComparisonPage {
        throw LiftRankServiceError.configurationMissing
    }
    func savedComparison(viewerID: UUID, targetID: UUID) async throws -> SavedComparisonBookmark {
        throw LiftRankServiceError.configurationMissing
    }
    func updateSavedComparison(
        viewerID: UUID, targetID: UUID, revision: String, settings: SavedComparisonSettings?
    ) async throws {
        throw LiftRankServiceError.configurationMissing
    }
    func submissions(viewerID: UUID) async throws -> [LiftSubmission] { try await submissions() }
    func comparisonRecords(with userID: UUID, viewerID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        try await comparisonRecords(with: userID)
    }
    func submission(id: UUID, ownerID: UUID, viewerID: UUID) async throws -> LiftSubmission? {
        try await submissions(forUserID: ownerID, viewerID: viewerID).first { $0.id == id }
    }
    func comparisonRecords(with userID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        throw LiftRankServiceError.configurationMissing
    }
    func submissions(forUserID userID: UUID) async throws -> [LiftSubmission] {
        try await submissions().filter { $0.userID == userID }
    }
    func removeSubmission(id: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func vote(liftID: UUID, vote: LiftVoteValue?) async throws { throw LiftRankServiceError.configurationMissing }
    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws { throw LiftRankServiceError.configurationMissing }
}
extension SocialService {
    func friendRequests(viewerID: UUID) async throws -> [FriendRequest] { try await friendRequests() }
    func searchProfiles(query: String, limit: Int, viewerID: UUID) async throws -> [PublicProfileCard] {
        try await searchProfiles(query: query, limit: limit)
    }
    func blocks(viewerID: UUID) async throws -> [UserBlockRecord] {
        try await blocks().filter { $0.blockerID == viewerID }
    }
    func report(userID: UUID, reason: ProfileReportReason, note: String) async throws { throw LiftRankServiceError.configurationMissing }
    func block(userID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func unblock(userID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func blocks() async throws -> [UserBlockRecord] { [] }
}
extension VerificationService {
    func moderate(liftID: UUID, decision: LiftModeratorDecision, note: String) async throws -> LiftSubmission { throw LiftRankServiceError.configurationMissing }
}
extension MediaUploadService {
    func uploadLiftVideo(localURL: URL, liftID: UUID, ownerID: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> LiftMediaAsset { throw LiftRankServiceError.configurationMissing }
    func signedPlaybackURL(assetID: UUID) async throws -> URL { throw LiftRankServiceError.configurationMissing }
    func signedPlaybackURL(assetID: UUID, viewerID: UUID) async throws -> URL {
        try await signedPlaybackURL(assetID: assetID)
    }
}
extension WorkoutSyncService {
    func publicWorkoutSummaries(for userID: UUID) async throws -> [PublicWorkoutSummary] { throw LiftRankServiceError.configurationMissing }
    func ownWorkoutShares(workoutIDs: [UUID], ownerID: UUID) async throws -> [UUID: WorkoutShareBaseline] {
        throw LiftRankServiceError.configurationMissing
    }
    func setWorkoutSharing(
        audience: WorkoutShareAudience, title: String, detail: String, baseline: WorkoutShareBaseline, ownerID: UUID
    ) async throws -> WorkoutShareBaseline {
        throw LiftRankServiceError.configurationMissing
    }
    func profileSharedWorkouts(
        ownerID: UUID, viewerID: UUID, before: SharedWorkoutCursor?, limit: Int, workoutID: UUID?, publicPreview: Bool
    ) async throws -> SharedWorkoutPage {
        throw LiftRankServiceError.configurationMissing
    }
    func profileCompletedLifts(
        ownerID: UUID, viewerID: UUID, before: CompletedLiftCursor?, publicPreview: Bool
    ) async throws -> CompletedLiftPage {
        throw LiftRankServiceError.configurationMissing
    }
    func setCompletedLiftPrivacy(_ isPrivate: Bool, baseline: CompletedLiftRecord, ownerID: UUID) async throws -> Bool {
        throw LiftRankServiceError.configurationMissing
    }
    func setPublishCompletedLifts(_ enabled: Bool, baseline: CompletedLiftPage, ownerID: UUID) async throws -> Bool {
        throw LiftRankServiceError.configurationMissing
    }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { throw LiftRankServiceError.configurationMissing }
    func deleteDuplicatePlan(_ document: WorkoutPlanDocument) async throws -> Bool { throw LiftRankServiceError.configurationMissing }
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
}

extension ProfileService {
    func hasPublicProfileLink(userID: UUID, viewerID: UUID) async throws -> Bool { false }
    func profileCard(userID: UUID) async throws -> PublicProfileCard {
        try await profileCard(userID: userID, viewerID: nil)
    }
    func waistMeasurements(ownerID: UUID) async throws -> [WaistMeasurement] { throw LiftRankServiceError.configurationMissing }
    func saveWaistMeasurement(_ measurement: WaistMeasurement, original: WaistMeasurement?, ownerID: UUID) async throws {
        throw LiftRankServiceError.configurationMissing
    }
    func deleteWaistMeasurement(_ original: WaistMeasurement, ownerID: UUID) async throws {
        throw LiftRankServiceError.configurationMissing
    }
}

extension LiftService {
    func submissions(forUserID userID: UUID, viewerID: UUID) async throws -> [LiftSubmission] {
        try await submissions(forUserID: userID)
    }
}
