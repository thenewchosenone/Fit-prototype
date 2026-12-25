import Combine
import Foundation


@MainActor
final class CompetitionStore: ObservableObject {
    @Published var filters = LeaderboardFilters(exerciseID: nil)
    @Published var verifiedOnly = true
    @Published var focusRequestID: UUID?
    @Published var uploadProgress = 0.0
    @Published var lastSubmissionResult: LiftSubmission?
    @Published private(set) var remoteLeaderboardEntries: [LeaderboardEntry]? {
        didSet {
            if oldValue != remoteLeaderboardEntries {
                remoteLeaderboardRevision &+= 1
            }
        }
    }
    @Published private(set) var currentUserTotalEntry: LeaderboardEntry?
    @Published private(set) var leaderboardError: String?
    @Published private(set) var isLeaderboardLoading = false
    @Published private(set) var playbackAccessGeneration = UUID()

    private let repository: any CompetitionRepository
    private var liftService: (any LiftService)?
    private var leaderboardService: (any LeaderboardService)?
    private var verificationService: (any VerificationService)?
    private var mediaUploadService: (any MediaUploadService)?
    private var analyticsService: (any AnalyticsService)?
    private let weightClasses: [WeightClass]
    private let calendar: Calendar
    private let now: () -> Date
    private let makeID: () -> UUID
    private var hasLoadedProductionData = false
    private var lastProductionRefreshAt: Date?
    private var productionUserID: UUID?
    @Published private var loadingProductionUserID: UUID?
    var isProductionDataLoading: Bool { loadingProductionUserID != nil }
    private var lastCurrentUserTotalRefreshAt: Date?
    private var loadingCurrentUserTotalUserID: UUID?
    private var remotePresentationGeneration = UUID()
    private var isRemotePresentationSuspended = false
    private var leaderboardRequestID: UUID?
    private var loadingLeaderboardUserID: UUID?
    private var loadingLeaderboardFilters: LeaderboardFilters?
    private var loadingLeaderboardVerifiedOnly: Bool?
    private var loadedLeaderboardFilters: LeaderboardFilters?
    private var loadedLeaderboardVerifiedOnly: Bool?
    private var lastLeaderboardRefreshAt: Date?
    private var loadedLeaderboardUserID: UUID?
    private var activeUploadID: UUID?
    private var submissionAccountGeneration = UUID()
    private let prepareForPRSharing: ((UUID, UUID) async -> Bool)?
    private var achievementRefreshTask: Task<Void, Never>?
    private var cachedLeaderboardEntries: [LeaderboardEntry]?
    private var cachedLeaderboardSignature: LeaderboardCacheSignature?
    private var remoteLeaderboardRevision = 0
    private var cachedLeaderboardEligibilityDates: [Date] = []
    private var cachedLeaderboardEligibilityLiftsRevision: Int?
    private var cachedCurrentUserLifts: [LiftSubmission]?
    private var cachedCurrentUserLiftsSignature: CurrentUserLiftsSignature?
    private var cachedPowerliftingTotal: Double?
    private var cachedPowerliftingTotalSignature: CurrentUserLiftsSignature?
    private var cachedOverallScore: Double?
    private var cachedOverallScoreSignature: OverallScoreSignature?
    private var cachedBestStrengthLifts: [String: LiftSubmission]?
    private var cachedBestStrengthLiftsSignature: CurrentUserLiftsSignature?
    private var cachedStrengthPerformances: [StrengthLiftPerformance]?
    private var cachedStrengthPerformancesSignature: CurrentUserLiftsSignature?
    private var cachedVisibleProfileLifts: [LiftSubmission]?
    private var cachedVisibleProfileLiftsSignature: VisibleProfileLiftsSignature?
    private var cachedPlaybackURLs: [LiftPlaybackIdentity: (url: URL, expiresAt: Date)] = [:]
    private var playbackCacheViewerID: UUID?
    private var pointReadPlaybackProofs: [UUID: (viewerID: UUID, identity: LiftPlaybackIdentity)] = [:]
    private var unavailablePlaybackLiftIDs: Set<UUID> = []
    private var profileSubmissionRequests: [UUID: UUID] = [:]
    private let uploadProgressStep = 0.025

    var liftsRevision: Int { repository.liftsRevision }

    func canViewProfile(_ profile: UserProfile, viewerID: UUID) -> Bool {
        guard profile.id != viewerID else { return true }
        switch profile.profileAudience {
        case .publicProfile:
            return true
        case .privateProfile, .friends:
            return false
        case .gym:
            guard profile.primaryGymID != UUID(uuidString: "00000000-0000-0000-0000-000000000000"),
                  let viewer = repository.profiles.first(where: { $0.id == viewerID }) else { return false }
            return viewer.primaryGymID == profile.primaryGymID
        }
    }

    init(
        repository: any CompetitionRepository,
        liftService: (any LiftService)? = nil,
        leaderboardService: (any LeaderboardService)? = nil,
        verificationService: (any VerificationService)? = nil,
        mediaUploadService: (any MediaUploadService)? = nil,
        analyticsService: (any AnalyticsService)? = nil,
        prepareForPRSharing: ((UUID, UUID) async -> Bool)? = nil,
        weightClasses: [WeightClass] = WeightClassCatalog.all,
        calendar: Calendar = .current,
        now: @escaping () -> Date = { .now },
        makeID: @escaping () -> UUID = { UUID() }
    ) {
        self.repository = repository
        self.liftService = liftService
        self.leaderboardService = leaderboardService
        self.verificationService = verificationService
        self.mediaUploadService = mediaUploadService
        self.analyticsService = analyticsService
        self.prepareForPRSharing = prepareForPRSharing
        self.weightClasses = weightClasses
        self.calendar = calendar
        self.now = now
        self.makeID = makeID
    }

    var isLeaderboardRequestPending: Bool {
        guard leaderboardService != nil else { return false }
        return isLeaderboardLoading
            || loadedLeaderboardFilters != filters
            || loadedLeaderboardVerifiedOnly != verifiedOnly
    }

    func suspendRemotePresentation() {
        remotePresentationGeneration = UUID()
        isRemotePresentationSuspended = true
        pointReadPlaybackProofs.removeAll()
        unavailablePlaybackLiftIDs.removeAll()
        invalidatePlaybackURLs()
        profileSubmissionRequests.removeAll()
        if let productionUserID {
            repository.lifts = repository.lifts.filter { $0.userID == productionUserID }
        }
        hasLoadedProductionData = false
        lastProductionRefreshAt = nil
        loadingProductionUserID = nil
        currentUserTotalEntry = nil
        lastCurrentUserTotalRefreshAt = nil
        loadingCurrentUserTotalUserID = nil
        remoteLeaderboardEntries = []
        leaderboardRequestID = nil
        lastLeaderboardRefreshAt = nil
        loadedLeaderboardUserID = nil
        loadedLeaderboardFilters = nil
        loadedLeaderboardVerifiedOnly = nil
        loadingLeaderboardUserID = nil
        loadingLeaderboardFilters = nil
        loadingLeaderboardVerifiedOnly = nil
        isLeaderboardLoading = false
        leaderboardError = nil
    }

    func resumeRemotePresentation(isDemo: Bool = false) {
        if isRemotePresentationSuspended {
            if isDemo {
                remoteLeaderboardEntries = nil
            } else {
                if liftService != nil { resetProductionDataIfNeeded() }
                remoteLeaderboardEntries = []
            }
        }
        isRemotePresentationSuspended = false
    }

    func updateServices(
        liftService: any LiftService,
        leaderboardService: any LeaderboardService,
        verificationService: any VerificationService,
        mediaUploadService: any MediaUploadService,
        analyticsService: any AnalyticsService
    ) {
        submissionAccountGeneration = UUID()
        activeUploadID = nil
        setUploadProgress(0)
        self.liftService = liftService
        self.leaderboardService = leaderboardService
        self.verificationService = verificationService
        self.mediaUploadService = mediaUploadService
        self.analyticsService = analyticsService
    }

    @discardableResult
    func refreshProductionData(force: Bool = false) async -> Bool {
        guard !isRemotePresentationSuspended, let liftService else { return false }
        resetProductionDataIfNeeded()
        let userID = repository.currentProfile.id
        let generation = remotePresentationGeneration
        let proofGeneration = playbackAccessGeneration
        if !force,
           hasLoadedProductionData,
           let lastProductionRefreshAt,
           now().timeIntervalSince(lastProductionRefreshAt) < 300 {
            return true
        }
        guard loadingProductionUserID != userID else { return false }
        loadingProductionUserID = userID
        defer {
            if loadingProductionUserID == userID, remotePresentationGeneration == generation {
                loadingProductionUserID = nil
            }
        }
        // Production must never retain seeded/demo rankings when loading fails.
        guard let submissions = try? await liftService.submissions(viewerID: userID) else {
            return false
        }
        guard repository.currentProfile.id == userID, remotePresentationGeneration == generation,
              playbackAccessGeneration == proofGeneration,
              !Task.isCancelled else { return false }
        replaceRefreshedLifts(submissions)
        hasLoadedProductionData = true
        lastProductionRefreshAt = now()
        return true
    }

    func gymLeaderboardEntries(gymID: UUID) async throws -> [LeaderboardEntry] {
        guard !isRemotePresentationSuspended else { throw CancellationError() }
        guard let leaderboardService else { throw LiftRankServiceError.configurationMissing }
        let userID = repository.currentProfile.id
        let generation = remotePresentationGeneration
        let entries = try await leaderboardService.entries(
            filters: LeaderboardFilters(exerciseID: nil, rankingType: .total, gymID: gymID),
            verifiedOnly: true, viewerID: userID
        )
        guard repository.currentProfile.id == userID, remotePresentationGeneration == generation, !Task.isCancelled else {
            throw LiftRankServiceError.sessionExpired
        }
        return Array(entries.prefix(5))
    }

    func refreshLeaderboard(force: Bool = false) async {
        guard !isRemotePresentationSuspended, let leaderboardService else { return }
        let userID = repository.currentProfile.id
        let requestFilters = filters
        let requestVerifiedOnly = verifiedOnly
        if !force,
           loadedLeaderboardUserID == userID,
           loadedLeaderboardFilters == requestFilters,
           loadedLeaderboardVerifiedOnly == requestVerifiedOnly,
           let lastLeaderboardRefreshAt,
           now().timeIntervalSince(lastLeaderboardRefreshAt) < 300 {
            return
        }
        guard !isLeaderboardLoading ||
                loadingLeaderboardUserID != userID ||
                loadingLeaderboardFilters != requestFilters ||
                loadingLeaderboardVerifiedOnly != requestVerifiedOnly else { return }
        lastLeaderboardRefreshAt = nil
        let requestID = makeID()
        leaderboardRequestID = requestID
        loadingLeaderboardUserID = userID
        loadingLeaderboardFilters = requestFilters
        loadingLeaderboardVerifiedOnly = requestVerifiedOnly
        isLeaderboardLoading = true
        remoteLeaderboardEntries = []
        leaderboardError = nil
        do {
            let entries = try await leaderboardService.entries(
                filters: requestFilters,
                verifiedOnly: requestVerifiedOnly, viewerID: userID
            )
            guard repository.currentProfile.id == userID else { return }
            guard leaderboardRequestID == requestID else { return }
            loadedLeaderboardFilters = requestFilters
            loadedLeaderboardVerifiedOnly = requestVerifiedOnly
            lastLeaderboardRefreshAt = now()
            loadedLeaderboardUserID = userID
            if remoteLeaderboardEntries != entries {
                remoteLeaderboardEntries = entries
            }
            leaderboardError = nil
            loadingLeaderboardUserID = nil
            loadingLeaderboardFilters = nil
            loadingLeaderboardVerifiedOnly = nil
            isLeaderboardLoading = false
        } catch {
            guard repository.currentProfile.id == userID else { return }
            guard leaderboardRequestID == requestID else { return }
            loadedLeaderboardFilters = requestFilters
            loadedLeaderboardVerifiedOnly = requestVerifiedOnly
            leaderboardError = error.localizedDescription
            loadingLeaderboardUserID = nil
            loadingLeaderboardFilters = nil
            loadingLeaderboardVerifiedOnly = nil
            isLeaderboardLoading = false
        }
    }

    func refreshCurrentUserTotalEntry(force: Bool = false) async {
        guard !isRemotePresentationSuspended, let leaderboardService else {
            currentUserTotalEntry = nil
            return
        }
        let userID = repository.currentProfile.id
        let generation = remotePresentationGeneration
        if !force,
           let lastCurrentUserTotalRefreshAt,
           now().timeIntervalSince(lastCurrentUserTotalRefreshAt) < 300 {
            return
        }
        guard loadingCurrentUserTotalUserID != userID else { return }
        loadingCurrentUserTotalUserID = userID
        defer {
            if loadingCurrentUserTotalUserID == userID, remotePresentationGeneration == generation {
                loadingCurrentUserTotalUserID = nil
            }
        }
        do {
            let entries = try await leaderboardService.entries(
                filters: LeaderboardFilters(rankingType: .total),
                verifiedOnly: true, viewerID: userID
            )
            guard repository.currentProfile.id == userID, remotePresentationGeneration == generation,
                  !Task.isCancelled else { return }
            currentUserTotalEntry = entries.first { $0.profile.id == userID && isSupportedLeaderboardLift($0.lift) }
            lastCurrentUserTotalRefreshAt = now()
        } catch {
            guard repository.currentProfile.id == userID, remotePresentationGeneration == generation,
                  !Task.isCancelled else { return }
            currentUserTotalEntry = nil
            lastCurrentUserTotalRefreshAt = now()
        }
    }

    var lifts: [LiftSubmission] { repository.lifts }

    var currentUserLifts: [LiftSubmission] {
        let signature = CurrentUserLiftsSignature(
            currentUserID: repository.currentProfile.id,
            liftsRevision: repository.liftsRevision
        )
        if let cachedCurrentUserLifts, cachedCurrentUserLiftsSignature == signature {
            return cachedCurrentUserLifts
        }
        let userLifts = repository.lifts.filter { $0.userID == repository.currentProfile.id }
        cachedCurrentUserLifts = userLifts
        cachedCurrentUserLiftsSignature = signature
        return userLifts
    }

    var pendingReviewLifts: [LiftSubmission] {
        repository.lifts.filter {
            !$0.hasUnavailableStatus && ($0.verificationStatus == .videoSubmitted || $0.verificationStatus == .selfReported)
        }
    }

    var powerliftingTotal: Double {
        let signature = CurrentUserLiftsSignature(
            currentUserID: repository.currentProfile.id,
            liftsRevision: repository.liftsRevision
        )
        if let cachedPowerliftingTotal, cachedPowerliftingTotalSignature == signature {
            return cachedPowerliftingTotal
        }
        let total = RankingCalculator.totalForUser(repository.currentProfile.id, lifts: repository.lifts)
        cachedPowerliftingTotal = total
        cachedPowerliftingTotalSignature = signature
        return total
    }

    var bestStrengthLifts: [String: LiftSubmission] {
        let signature = CurrentUserLiftsSignature(
            currentUserID: repository.currentProfile.id,
            liftsRevision: repository.liftsRevision
        )
        if let cachedBestStrengthLifts, cachedBestStrengthLiftsSignature == signature {
            return cachedBestStrengthLifts
        }
        let lifts = currentUserLifts
        let best = [
            "bench": RankingCalculator.bestLift(exerciseID: "bench", submissions: lifts),
            "squat": RankingCalculator.bestLift(exerciseID: "squat", submissions: lifts),
            "deadlift": RankingCalculator.bestLift(exerciseID: "deadlift", submissions: lifts)
        ].compactMapValues { $0 }
        cachedBestStrengthLifts = best
        cachedBestStrengthLiftsSignature = signature
        return best
    }

    var strengthPerformances: [StrengthLiftPerformance] {
        let signature = CurrentUserLiftsSignature(
            currentUserID: repository.currentProfile.id,
            liftsRevision: repository.liftsRevision
        )
        if let cachedStrengthPerformances, cachedStrengthPerformancesSignature == signature {
            return cachedStrengthPerformances
        }
        let performances = RankingCalculator.strengthPerformances(fromSubmissions: currentUserLifts)
        cachedStrengthPerformances = performances
        cachedStrengthPerformancesSignature = signature
        return performances
    }

    var relativeTotal: Double {
        RankingCalculator.relativeTotal(
            total: powerliftingTotal,
            bodyweight: repository.currentProfile.bodyweightPounds
        )
    }

    func compareLifts(with profile: UserProfile, viewerIsFirst: Bool? = nil, settings: SavedComparisonSettings? = nil) async throws
        -> (comparisons: [RivalLiftComparison], workoutSetsShared: Bool) {
        guard !isRemotePresentationSuspended else { throw CancellationError() }
        let userID = repository.currentProfile.id
        let generation = remotePresentationGeneration
        let proofGeneration = playbackAccessGeneration
        guard profile.id != userID, profile.profileAudience == .publicProfile,
              canViewProfile(profile, viewerID: userID) else { return ([], false) }
        guard let liftService else { throw LiftRankServiceError.configurationMissing }
        let response: (lifts: [LiftSubmission], workoutSetsShared: Bool)
        if let viewerIsFirst {
            response = try await liftService.headToHeadComparison(targetID: profile.id, viewerID: userID,
                                                                  viewerIsFirst: viewerIsFirst, settings: settings)
        } else {
            response = try await liftService.comparisonRecords(with: profile.id, viewerID: userID)
        }
        guard repository.currentProfile.id == userID, remotePresentationGeneration == generation,
              playbackAccessGeneration == proofGeneration, !Task.isCancelled else {
            throw LiftRankServiceError.sessionExpired
        }
        return (RankingCalculator.rivalLiftComparisons(ownID: userID, rivalID: profile.id, lifts: response.lifts), response.workoutSetsShared)
    }

    @discardableResult
    func refreshProfileSubmissions(for profileID: UUID) async throws -> [LiftSubmission] {
        guard !isRemotePresentationSuspended else { throw CancellationError() }
        guard let liftService else { throw LiftRankServiceError.configurationMissing }
        let viewerID = repository.currentProfile.id
        let requestID = UUID()
        let proofGeneration = playbackAccessGeneration
        profileSubmissionRequests[profileID] = requestID
        defer {
            if profileSubmissionRequests[profileID] == requestID { profileSubmissionRequests[profileID] = nil }
        }
        let submissions = try await liftService.submissions(forUserID: profileID, viewerID: viewerID)
        try Task.checkCancellation()
        guard repository.currentProfile.id == viewerID else {
            throw LiftRankServiceError.sessionExpired
        }
        guard profileSubmissionRequests[profileID] == requestID, playbackAccessGeneration == proofGeneration else {
            throw CancellationError()
        }
        let returnedIDs = Set(submissions.map(\.id))
        let withdrawnIDs = repository.lifts.filter { $0.userID == profileID && !returnedIDs.contains($0.id) }.map(\.id)
            + pointReadPlaybackProofs.values.filter {
                $0.viewerID == viewerID && $0.identity.ownerID == profileID && !returnedIDs.contains($0.identity.liftID)
            }.map { $0.identity.liftID }
        let hadNewWithdrawals = !Set(withdrawnIDs).isSubset(of: unavailablePlaybackLiftIDs)
        for id in withdrawnIDs { pointReadPlaybackProofs[id] = nil }
        unavailablePlaybackLiftIDs.formUnion(withdrawnIDs)
        if hadNewWithdrawals { invalidatePlaybackURLs() }
        replaceRefreshedLifts(repository.lifts.filter { $0.userID != profileID } + submissions)
        return submissions
    }

    private func replaceRefreshedLifts(_ submissions: [LiftSubmission]) {
        let restoredIDs = Set(submissions.filter { !$0.hasUnavailableStatus }.map(\.id))
        let restoredAccess = !unavailablePlaybackLiftIDs.isDisjoint(with: restoredIDs)
        guard restoredAccess || repository.lifts != submissions else { return }
        unavailablePlaybackLiftIDs.subtract(restoredIDs)
        for lift in submissions { pointReadPlaybackProofs[lift.id] = nil }
        if restoredAccess || Set(repository.lifts.map(\.playbackIdentity)) != Set(submissions.map(\.playbackIdentity)) {
            invalidatePlaybackURLs()
        }
        repository.lifts = submissions
        if let currentUserTotalEntry, !isSupportedLeaderboardLift(currentUserTotalEntry.lift) {
            self.currentUserTotalEntry = nil
        }
    }

    func visibleProfileLifts(
        for profileID: UUID,
        viewerID: UUID,
        includeLiftsWithoutVideo: Bool
    ) async -> [LiftSubmission] {
        if let profile = repository.profiles.first(where: { $0.id == profileID }),
           !canViewProfile(profile, viewerID: viewerID) {
            return []
        }
        let signature = VisibleProfileLiftsSignature(
            profileID: profileID,
            viewerID: viewerID,
            includeLiftsWithoutVideo: includeLiftsWithoutVideo,
            liftsRevision: repository.liftsRevision,
            profilesRevision: repository.profilesRevision
        )
        if let cached = cachedVisibleProfileLifts(for: signature) {
            return cached
        }

        let allLifts = repository.lifts
        let prepared = await Task.detached(priority: .userInitiated) {
            ProfileLiftVideoLibrary.visibleLifts(
                for: profileID,
                viewerID: viewerID,
                allLifts: allLifts,
                includeLiftsWithoutVideo: includeLiftsWithoutVideo
            )
        }.value
        guard repository.liftsRevision == signature.liftsRevision else {
            return await visibleProfileLifts(
                for: profileID,
                viewerID: viewerID,
                includeLiftsWithoutVideo: includeLiftsWithoutVideo
            )
        }
        guard !Task.isCancelled else { return prepared }
        cachedVisibleProfileLifts = prepared
        cachedVisibleProfileLiftsSignature = signature
        return prepared
    }

    func cachedVisibleProfileLifts(
        for profileID: UUID,
        viewerID: UUID,
        includeLiftsWithoutVideo: Bool
    ) -> [LiftSubmission]? {
        cachedVisibleProfileLifts(for: VisibleProfileLiftsSignature(
            profileID: profileID,
            viewerID: viewerID,
            includeLiftsWithoutVideo: includeLiftsWithoutVideo,
            liftsRevision: repository.liftsRevision,
            profilesRevision: repository.profilesRevision
        ))
    }

    var overallScore: Double {
        let signature = OverallScoreSignature(
            currentUserID: repository.currentProfile.id,
            bodyweightPounds: repository.currentProfile.bodyweightPounds,
            liftsRevision: repository.liftsRevision
        )
        if let cachedOverallScore, cachedOverallScoreSignature == signature {
            return cachedOverallScore
        }
        let userLifts = currentUserLifts.filter { !$0.hasUnavailableStatus }
        let total = powerliftingTotal
        let relativeTotal = RankingCalculator.relativeTotal(
            total: total,
            bodyweight: repository.currentProfile.bodyweightPounds
        )
        let best = userLifts.map(\.estimatedOneRepMax).max() ?? 0
        let recentProgress = userLifts.isEmpty ? 0.0 : 74.0
        let score = RankingCalculator.overallScore(
            relativeStrength: min(100, relativeTotal * 22),
            absoluteStrength: min(100, best / 6),
            recentProgress: recentProgress
        )
        cachedOverallScore = score
        cachedOverallScoreSignature = signature
        return score
    }

    func leaderboardSnapshotDate(referenceDate: Date) -> Date {
        calendar.startOfDay(for: referenceDate)
    }

    func nextLeaderboardUpdateDate(referenceDate: Date) -> Date {
        calendar.date(byAdding: .day, value: 1, to: leaderboardSnapshotDate(referenceDate: referenceDate))
            ?? referenceDate
    }

    func leaderboardEntries(referenceDate: Date) -> [LeaderboardEntry] {
        guard !isRemotePresentationSuspended else { return [] }
        let snapshotDate = leaderboardSnapshotDate(referenceDate: referenceDate)
        let eligibleLiftCount = leaderboardEligibleLiftCount(at: referenceDate)
        let signature = LeaderboardCacheSignature(
            snapshotDate: snapshotDate,
            eligibleLiftCount: eligibleLiftCount,
            filters: filters,
            verifiedOnly: verifiedOnly,
            currentUserID: repository.currentProfile.id,
            liftsRevision: repository.liftsRevision,
            profilesRevision: repository.profilesRevision,
            remoteEntriesRevision: remoteLeaderboardRevision
        )
        if let cachedLeaderboardEntries, cachedLeaderboardSignature == signature {
            return cachedLeaderboardEntries
        }

        let entries: [LeaderboardEntry]
        if let remoteLeaderboardEntries {
            let unavailableIDs = Set(repository.lifts.filter(\.hasUnavailableStatus).map(\.id)).union(unavailablePlaybackLiftIDs)
                .union(pointReadPlaybackProofs.values.filter {
                    $0.viewerID == repository.currentProfile.id
                        && ($0.identity.evidence == .unavailable || $0.identity.moderation == .unavailable)
                }.map { $0.identity.liftID })
            entries = remoteLeaderboardEntries.filter {
                !unavailableIDs.contains($0.lift.id) && remoteLeaderboardEntryMatches($0, verificationLevel: filters.verificationLevel)
            }
        } else {
            var filtered = repository.lifts.filter {
                !$0.hasUnavailableStatus && $0.leaderboardEligibleAt <= referenceDate && $0.resolvedModerationStatus == .clear
            }
            if verifiedOnly {
                filtered = filtered.filter { $0.resolvedEvidenceStatus == .videoBacked }
            }
            let profileByID = Dictionary(uniqueKeysWithValues: repository.profiles.map { ($0.id, $0) })

            if let exerciseID = filters.exerciseID {
                filtered = filtered.filter { RankingCalculator.matchesExerciseID($0, exerciseID: exerciseID) }
            }
            if let repetitionCount = filters.repetitionCount {
                filtered = filtered.filter { $0.repetitions == repetitionCount }
            }
            if let status = filters.verificationLevel {
                let evidenceStatus: LiftEvidenceStatus = status == .selfReported ? .selfReported : .videoBacked
                filtered = filtered.filter { $0.resolvedEvidenceStatus == evidenceStatus }
            }
            if let gymID = filters.gymID {
                filtered = filtered.filter { $0.gymID == gymID }
            }
            if let cityID = filters.cityID {
                filtered = filtered.filter { profileByID[$0.userID]?.cityID == cityID }
            }
            if let city = filters.city, !city.isEmpty {
                filtered = filtered.filter {
                    profileByID[$0.userID]?.city.caseInsensitiveCompare(city) == .orderedSame
                }
            }
            if let state = filters.state, !state.isEmpty {
                filtered = filtered.filter {
                    profileByID[$0.userID]?.state.caseInsensitiveCompare(state) == .orderedSame
                }
            }
            if let country = filters.country, !country.isEmpty {
                filtered = filtered.filter {
                    profileByID[$0.userID]?.countryCode?.caseInsensitiveCompare(country) == .orderedSame
                }
            }
            if let sexCategory = filters.sexCategory {
                filtered = filtered.filter { profileByID[$0.userID]?.sexCategory == sexCategory }
            }
            if let ageGroup = filters.ageGroup, !ageGroup.isEmpty {
                filtered = filtered.filter { profileByID[$0.userID]?.ageGroup == ageGroup }
            }
            if let experienceLevel = filters.experienceLevel {
                filtered = filtered.filter { profileByID[$0.userID]?.experienceLevel == experienceLevel }
            }
            if let weightClassID = filters.weightClassID {
                filtered = filtered.filter { lift in
                    guard let profile = profileByID[lift.userID] else { return false }
                    return RankingCalculator.weightClass(
                        for: lift.bodyweightAtLift,
                        sexCategory: profile.sexCategory,
                        classes: weightClasses
                    )?.id == weightClassID
                }
            }
            filtered = filtered.filter { isLift($0, inTimeRange: filters.timeRange) }

            entries = RankingCalculator.leaderboardEntries(
                profiles: repository.profiles,
                lifts: filtered,
                rankingType: filters.rankingType,
                verifiedOnly: verifiedOnly,
                currentUserID: repository.currentProfile.id,
                exerciseID: filters.exerciseID,
                repetitionCount: filters.repetitionCount
            )
        }

        cachedLeaderboardSignature = signature
        cachedLeaderboardEntries = entries
        return entries
    }

    func selectLeaderboardExercise(_ exerciseID: String?) {
        filters.exerciseID = exerciseID
        filters.repetitionCount = nil
        if exerciseID == nil {
            filters.rankingType = .total
        } else if filters.rankingType == .total || filters.rankingType == .relativeTotal {
            filters.rankingType = .absolute
        }
    }

    func normalizeFilters() {
        var normalized = filters
        if let weightClassID = normalized.weightClassID,
           !weightClasses.contains(where: { $0.id == weightClassID }) {
            normalized.weightClassID = nil
        }
        if normalized.exerciseID == nil {
            normalized.repetitionCount = nil
        } else if normalized.rankingType == .total || normalized.rankingType == .relativeTotal {
            normalized.rankingType = .absolute
        }
        guard normalized != filters else { return }
        filters = normalized
    }

    func requestFocus(filters: LeaderboardFilters, verifiedOnly: Bool = true) {
        self.filters = filters
        self.verifiedOnly = verifiedOnly
        focusRequestID = makeID()
    }

    func makeSubmission(
        exercise: Exercise,
        weight: Double,
        unit: UnitSystem,
        reps: Int,
        isActual: Bool,
        bodyweight: Double,
        date: Date,
        gymID: UUID?,
        equipment: EquipmentType,
        visibility: LiftVisibility,
        videoURL: URL?,
        caption: String,
        requestVerification: Bool,
        reservedSubmissionID: UUID? = nil
    ) -> LiftSubmission? {
        if let gymID, !repository.joinedGymIDs.contains(gymID) { return nil }

        let oneRep = isActual
            ? weight
            : RankingCalculator.epleyOneRepMax(weight: weight, repetitions: reps)
        let oneRepPounds = unit == .pounds ? oneRep : RankingCalculator.kilogramsToPounds(oneRep)
        let movement = CompetitiveMovement.resolve(exerciseID: exercise.id)
        let timestamp = now()
        return LiftSubmission(
            id: reservedSubmissionID ?? makeID(),
            userID: repository.currentProfile.id,
            exerciseID: movement?.canonicalExerciseID ?? exercise.id,
            exerciseName: exercise.name,
            weight: weight,
            unit: unit,
            normalizedWeightKilograms: unit == .pounds
                ? RankingCalculator.poundsToKilograms(weight)
                : weight,
            repetitions: reps,
            isActualOneRepMax: isActual,
            estimatedOneRepMax: unit == .pounds
                ? oneRep
                : RankingCalculator.kilogramsToPounds(oneRep),
            bodyweightAtLift: bodyweight,
            bodyweightMultiple: RankingCalculator.bodyweightMultiple(
                oneRepMax: oneRepPounds,
                bodyweight: bodyweight
            ),
            equipmentType: equipment,
            variation: exercise.name,
            gymID: gymID,
            performedAt: date,
            localVideoURL: videoURL,
            remoteVideoURL: nil,
            caption: caption,
            verificationStatus: requestVerification && videoURL != nil ? .videoSubmitted : .selfReported,
            visibility: visibility,
            leaderboardEligibleAt: timestamp,
            createdAt: timestamp,
            updatedAt: timestamp,
            competitiveMovement: movement,
            evidenceStatus: .selfReported,
            moderationStatus: .clear,
            weightPerHand: movement?.recordsWeightPerHand ?? false
        )
    }

    func submitLift(
        exercise: Exercise,
        weight: Double,
        unit: UnitSystem,
        reps: Int,
        isActual: Bool,
        bodyweight: Double,
        date: Date,
        gymID: UUID?,
        equipment: EquipmentType,
        visibility: LiftVisibility,
        videoURL: URL?,
        caption: String,
        requestVerification: Bool,
        reservedSubmissionID: UUID? = nil,
        workoutPR: WorkoutPRCandidate? = nil
    ) async -> LiftSubmission? {
        let userID = repository.currentProfile.id
        let generation = submissionAccountGeneration
        let initialStage: StagedLiftVideo?
        do {
            if let reservedSubmissionID {
                initialStage = try mediaUploadService?.stagedLiftVideo(ownerID: userID, liftID: reservedSubmissionID)
            } else {
                initialStage = nil
            }
        } catch {
            return nil
        }
        guard let liftService,
              var submission = initialStage?.submission ?? makeSubmission(
                exercise: exercise,
                weight: weight,
                unit: unit,
                reps: reps,
                isActual: isActual,
                bodyweight: bodyweight,
                date: date,
                gymID: gymID,
                equipment: equipment,
                visibility: visibility,
                videoURL: videoURL,
                caption: caption,
                requestVerification: requestVerification,
                reservedSubmissionID: reservedSubmissionID
              ) else {
            setLastSubmissionResult(nil)
            return nil
        }

        let submittedID = submission.id
        let uploadID = UUID()
        activeUploadID = uploadID
        setUploadProgress(0)
        defer {
            if activeUploadID == uploadID { activeUploadID = nil }
        }
        var stagedVideo = initialStage
        var restoredSubmission = false
        var confirmingCurrentProof = false
        do {
            let sourcePR = try workoutPRSource(submissionID: submittedID, supplied: workoutPR, staged: initialStage?.workoutPR)
            if stagedVideo == nil, let videoURL, let mediaUploadService {
                try await mediaUploadService.stageLiftVideo(localURL: videoURL, for: submission, workoutPR: sourcePR)
                stagedVideo = try mediaUploadService.stagedLiftVideo(ownerID: userID, liftID: submittedID)
            }
            guard isCurrentSubmissionAccount(userID, generation: generation) else { return nil }
            let originalSubmission = stagedVideo?.submission ?? submission
            let reconcile = reservedSubmissionID != nil || stagedVideo != nil
            if let sourcePR {
                restoredSubmission = stagedVideo?.liftWasConfirmed == true
                (submission, confirmingCurrentProof) = try await resolveWorkoutPR(
                    sourcePR, using: liftService, submissionID: submittedID, ownerID: userID, generation: generation,
                    submission: restoredSubmission ? nil : originalSubmission, staged: stagedVideo
                )
            } else if reconcile,
               let saved = try await liftService.submission(id: submittedID, ownerID: userID, viewerID: userID) {
                guard matchesReservedSubmission(saved, original: originalSubmission) else { return nil }
                submission = saved
                restoredSubmission = true
            } else {
                guard isCurrentSubmissionAccount(userID, generation: generation),
                      stagedVideo?.liftWasConfirmed != true else { return nil }
                submission = try await liftService.submit(originalSubmission)
            }
            guard isCurrentSubmissionAccount(userID, generation: generation),
                  submission.id == submittedID, submission.userID == userID,
                  !reconcile || confirmingCurrentProof || matchesReservedSubmission(submission, original: originalSubmission)
            else { return nil }
            if stagedVideo != nil { try mediaUploadService?.confirmStagedLiftVideo(ownerID: userID, liftID: submittedID) }
        } catch {
            guard isCurrentSubmissionAccount(userID, generation: generation), activeUploadID == uploadID else { return nil }
            setLastSubmissionResult(nil)
            return nil
        }
        guard isCurrentSubmissionAccount(userID, generation: generation),
              submission.id == submittedID, submission.userID == userID else { return nil }

        let movementName = submission.competitiveMovement?.rawValue ?? "noncanonical"
        if !restoredSubmission { await track(.prSubmitted, userID: userID, properties: ["movement": movementName]) }
        guard isCurrentSubmissionAccount(userID, generation: generation) else { return nil }
        submission.localVideoURL = submission.hasUnavailableStatus || stagedVideo != nil ? nil : videoURL

        if !submission.hasUnavailableStatus, (videoURL != nil || stagedVideo != nil), let mediaUploadService {
            do {
                let progress: @Sendable (Double) -> Void = { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.activeUploadID == uploadID,
                              self.isCurrentSubmissionAccount(userID, generation: generation) else { return }
                        self.setUploadProgress(value)
                    }
                }
                let asset: LiftMediaAsset
                if stagedVideo != nil || submission.videoAssetID != nil {
                    let source = confirmingCurrentProof ? nil : videoURL.flatMap { url in
                        stagedVideo != nil && !FileManager.default.fileExists(atPath: url.path) ? nil : url
                    }
                    asset = try await mediaUploadService.resumeLiftVideo(
                        localURL: source, liftID: submittedID, ownerID: userID,
                        currentAssetID: submission.videoAssetID, progress: progress
                    )
                } else if let videoURL {
                    asset = try await mediaUploadService.uploadLiftVideo(
                        localURL: videoURL, liftID: submittedID, ownerID: userID, progress: progress
                    )
                } else {
                    throw LiftVideoAttachmentError.attemptUnavailable
                }
                guard isCurrentSubmissionAccount(userID, generation: generation) else { return nil }
                guard asset.ownerID == userID else { throw LiftVideoAttachmentError.unconfirmed }
                submission.videoAssetID = asset.id
                submission.evidenceStatus = .videoBacked
                submission.verificationStatus = .videoVerified
                submission.remoteVideoURL = nil
                if activeUploadID == uploadID { setUploadProgress(1) }
                await track(.videoBackedPRSubmitted, userID: userID, properties: ["movement": movementName])
            } catch {
                guard isCurrentSubmissionAccount(userID, generation: generation) else { return nil }
                if submission.videoAssetID != nil {
                    return nil
                } else if error is LiftVideoAttachmentError {
                    // Keep the saved lift visible without presenting an unconfirmed proof state.
                    submission.evidenceStatus = .unavailable
                } else {
                    submission.evidenceStatus = .selfReported
                    submission.verificationStatus = .selfReported
                }
                submission.localVideoURL = nil
                submission.remoteVideoURL = nil
                if activeUploadID == uploadID { setUploadProgress(0) }
            }
        }

        guard isCurrentSubmissionAccount(userID, generation: generation) else { return nil }
        upsert(submission, refreshAchievements: false)
        scheduleAchievementRefresh()
        return submission
    }

    private func matchesReservedSubmission(_ saved: LiftSubmission, original: LiftSubmission) -> Bool {
        saved.id == original.id &&
        saved.userID == original.userID &&
        saved.exerciseID == original.exerciseID &&
        saved.weight == original.weight &&
        saved.unit == original.unit &&
        saved.repetitions == original.repetitions &&
        saved.isActualOneRepMax == original.isActualOneRepMax &&
        saved.gymID == original.gymID &&
        saved.equipmentType == original.equipmentType &&
        saved.variation == original.variation &&
        saved.visibility == original.visibility &&
        saved.caption == original.caption &&
        floor(saved.performedAt.timeIntervalSince1970) == floor(original.performedAt.timeIntervalSince1970)
    }

    func authorizedLiftForPresentation(_ lift: LiftSubmission) async throws -> LiftSubmission? {
        guard !isRemotePresentationSuspended, let liftService else { return nil }
        let viewerID = repository.currentProfile.id
        let generation = remotePresentationGeneration
        let playbackGeneration = playbackAccessGeneration
        let previous = playbackIdentity(liftID: lift.id, viewerID: viewerID)
        let loaded = try await liftService.submission(id: lift.id, ownerID: lift.userID, viewerID: viewerID)
        guard !Task.isCancelled, repository.currentProfile.id == viewerID,
              remotePresentationGeneration == generation,
              playbackAccessGeneration == playbackGeneration,
              previous == playbackIdentity(liftID: lift.id, viewerID: viewerID) else {
            throw CancellationError()
        }
        // Only reuse a device file for the same, still-authorized proof.
        guard var loaded, loaded.id == lift.id, loaded.userID == lift.userID,
              !loaded.hasUnavailableStatus || loaded.userID == viewerID else {
            pointReadPlaybackProofs[lift.id] = nil
            if unavailablePlaybackLiftIDs.insert(lift.id).inserted {
                invalidatePlaybackURLs()
                if currentUserTotalEntry?.lift.id == lift.id { currentUserTotalEntry = nil }
            }
            return nil
        }
        if unavailablePlaybackLiftIDs.remove(loaded.id) != nil { invalidatePlaybackURLs() }
        let existing = repository.lifts.first(where: { $0.id == lift.id })
        let localProof = existing ?? lift
        if !loaded.hasUnavailableStatus, loaded.userID == viewerID,
           let assetID = loaded.videoAssetID, assetID == localProof.videoAssetID {
            loaded.localVideoURL = localProof.localVideoURL
        }
        if let existing, existing.playbackIdentity != loaded.playbackIdentity {
            upsert(loaded, refreshAchievements: false)
        } else if existing == nil {
            pointReadPlaybackProofs[loaded.id] = (viewerID, loaded.playbackIdentity)
            if previous != loaded.playbackIdentity && (previous != nil || loaded.hasUnavailableStatus) {
                invalidatePlaybackURLs()
            }
            if loaded.hasUnavailableStatus && currentUserTotalEntry?.lift.id == loaded.id {
                currentUserTotalEntry = nil
            }
        }
        return loaded
    }

    func isPlaybackProofCurrent(_ lift: LiftSubmission, viewerID: UUID, generation: UUID) -> Bool {
        guard !isRemotePresentationSuspended, !lift.hasUnavailableStatus, viewerID == repository.currentProfile.id,
              generation == playbackAccessGeneration, !unavailablePlaybackLiftIDs.contains(lift.id) else { return false }
        return playbackIdentity(liftID: lift.id, viewerID: viewerID) == lift.playbackIdentity
    }

    private func playbackIdentity(liftID: UUID, viewerID: UUID) -> LiftPlaybackIdentity? {
        if let stored = repository.lifts.first(where: { $0.id == liftID }) { return stored.playbackIdentity }
        guard let point = pointReadPlaybackProofs[liftID], point.viewerID == viewerID else { return nil }
        return point.identity
    }

    func isSupportedLeaderboardLift(_ lift: LiftSubmission) -> Bool {
        guard !lift.hasUnavailableStatus, !unavailablePlaybackLiftIDs.contains(lift.id) else { return false }
        let identity = playbackIdentity(liftID: lift.id, viewerID: repository.currentProfile.id)
        return identity?.evidence != .unavailable && identity?.moderation != .unavailable
    }

    func playbackURL(for lift: LiftSubmission, forceRefresh: Bool = false) async -> URL? {
        let viewerID = repository.currentProfile.id
        let generation = playbackAccessGeneration
        if playbackCacheViewerID != viewerID {
            cachedPlaybackURLs.removeAll()
            playbackCacheViewerID = viewerID
        }
        guard isPlaybackProofCurrent(lift, viewerID: viewerID, generation: generation) else { return nil }
        if let localURL = lift.localVideoURL,
           lift.userID == viewerID || (lift.demoMediaID != nil && lift.videoAssetID == nil),
           !localURL.isFileURL || FileManager.default.fileExists(atPath: localURL.path) {
            return localURL
        }
        guard let assetID = lift.videoAssetID else { return lift.remoteVideoURL }
        let identity = lift.playbackIdentity
        let requestedAt = now()
        if !forceRefresh, let cached = cachedPlaybackURLs[identity], cached.expiresAt > requestedAt { return cached.url }
        cachedPlaybackURLs[identity] = nil

        let expiresAt = requestedAt.addingTimeInterval(240)
        guard let mediaUploadService,
              let signedURL = try? await mediaUploadService.signedPlaybackURL(assetID: assetID, viewerID: viewerID),
              isPlaybackProofCurrent(lift, viewerID: viewerID, generation: generation),
              expiresAt > now(), !Task.isCancelled else { return nil }
        cachedPlaybackURLs[identity] = (signedURL, expiresAt)
        return signedURL
    }

    func invalidatePlaybackURLs() {
        cachedPlaybackURLs.removeAll()
        cachedLeaderboardSignature = nil
        playbackAccessGeneration = UUID()
    }

    func updateVerification(
        for lift: LiftSubmission,
        status: VerificationStatus,
        note: String?
    ) async -> LiftSubmission? {
        let userID = repository.currentProfile.id
        guard !lift.hasUnavailableStatus,
              repository.lifts.first(where: { $0.id == lift.id })?.hasUnavailableStatus != true,
              let verificationService,
              let updated = try? await verificationService.updateVerification(
                for: lift,
                status: status,
                note: note
              ) else { return nil }
        guard repository.currentProfile.id == userID else { return nil }
        upsert(updated)
        return updated
    }

    func report(_ lift: LiftSubmission, reason: LiftReportReason, note: String) async -> Bool {
        let userID = repository.currentProfile.id
        guard lift.userID != userID, let liftService else { return false }
        do {
            try await liftService.report(liftID: lift.id, reason: reason, note: note)
            return repository.currentProfile.id == userID
        } catch {
            return false
        }
    }

    func removeSubmission(_ lift: LiftSubmission) async throws {
        let userID = repository.currentProfile.id
        guard lift.userID == userID else { throw LiftRankServiceError.permissionDenied }
        guard let liftService else { throw LiftRankServiceError.configurationMissing }
        let generation = remotePresentationGeneration
        guard !lift.hasUnavailableStatus,
              repository.lifts.first(where: { $0.id == lift.id })?.hasUnavailableStatus != true,
              let current = try await authorizedLiftForPresentation(lift), !current.hasUnavailableStatus,
              current.requiresCoordinatedRemoval == lift.requiresCoordinatedRemoval else {
            throw LiftRankServiceError.server("Lift status unavailable. Refresh the submission before removing it.")
        }
        try await liftService.removeSubmission(id: lift.id)
        mediaUploadService?.clearLiftVideoRecovery(ownerID: userID, liftID: lift.id)
        guard repository.currentProfile.id == userID, remotePresentationGeneration == generation else {
            throw LiftRankServiceError.sessionExpired
        }
        repository.lifts.removeAll { $0.id == lift.id }
        pointReadPlaybackProofs[lift.id] = nil
        unavailablePlaybackLiftIDs.insert(lift.id)
        if currentUserTotalEntry?.lift.id == lift.id { currentUserTotalEntry = nil }
        invalidatePlaybackURLs()
        profileSubmissionRequests.removeAll()
        repository.refreshAchievementUnlocks(now: now())
    }

    private func upsert(_ submission: LiftSubmission, refreshAchievements: Bool = true) {
        pointReadPlaybackProofs[submission.id] = nil
        let restoredAccess = !submission.hasUnavailableStatus && unavailablePlaybackLiftIDs.remove(submission.id) != nil
        if let index = repository.lifts.firstIndex(where: { $0.id == submission.id }) {
            guard restoredAccess || repository.lifts[index] != submission else { return }
            if restoredAccess || repository.lifts[index].playbackIdentity != submission.playbackIdentity {
                invalidatePlaybackURLs()
            }
            repository.lifts[index] = submission
        } else {
            invalidatePlaybackURLs()
            repository.lifts.insert(submission, at: 0)
        }
        if let currentUserTotalEntry, !isSupportedLeaderboardLift(currentUserTotalEntry.lift) {
            self.currentUserTotalEntry = nil
        }
        if refreshAchievements {
            repository.refreshAchievementUnlocks(now: now())
        }
    }

    private func scheduleAchievementRefresh() {
        achievementRefreshTask?.cancel()
        let userID = repository.currentProfile.id
        achievementRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.achievementRefreshTask = nil
            guard self.repository.currentProfile.id == userID else { return }
            self.repository.refreshAchievementUnlocks(now: self.now())
        }
    }

    private func track(_ name: AnalyticsEventName, userID: UUID, properties: [String: String]) async {
        guard let analyticsService else { return }
        await analyticsService.track(AnalyticsEventRecord(
            id: makeID(),
            userID: userID,
            name: name,
            occurredAt: now(),
            properties: properties
        ))
    }

    private func resetProductionDataIfNeeded() {
        guard productionUserID != repository.currentProfile.id else { return }
        let isAccountChange = productionUserID != nil
        productionUserID = repository.currentProfile.id
        hasLoadedProductionData = false
        lastProductionRefreshAt = nil
        lastCurrentUserTotalRefreshAt = nil
        loadingCurrentUserTotalUserID = nil
        repository.lifts = []
        if isAccountChange {
            submissionAccountGeneration = UUID()
            repository.achievementUnlocks = []
            repository.rankingHistory = []
        }
        remoteLeaderboardEntries = nil
        currentUserTotalEntry = nil
        pointReadPlaybackProofs.removeAll()
        unavailablePlaybackLiftIDs.removeAll()
        invalidatePlaybackURLs()
        leaderboardRequestID = nil
        loadedLeaderboardFilters = nil
        loadedLeaderboardVerifiedOnly = nil
        lastLeaderboardRefreshAt = nil
        isLeaderboardLoading = false
        loadedLeaderboardUserID = nil
        activeUploadID = nil
        achievementRefreshTask?.cancel()
        achievementRefreshTask = nil
        setLastSubmissionResult(nil)
        leaderboardError = nil
        setUploadProgress(0)
    }

    private func isCurrentSubmissionAccount(_ ownerID: UUID, generation: UUID) -> Bool {
        repository.currentProfile.id == ownerID && submissionAccountGeneration == generation
    }

    private func setUploadProgress(_ value: Double) {
        let clampedValue = min(1, max(0, value))
        let shouldPublish = clampedValue == 0 ||
            clampedValue == 1 ||
            abs(uploadProgress - clampedValue) >= uploadProgressStep
        guard shouldPublish, uploadProgress != clampedValue else { return }
        uploadProgress = clampedValue
    }

    private func setLastSubmissionResult(_ value: LiftSubmission?) {
        guard lastSubmissionResult != value else { return }
        lastSubmissionResult = value
    }

    private func isLift(_ lift: LiftSubmission, inTimeRange range: String) -> Bool {
        let referenceDate = now()
        switch range {
        case "This year":
            return calendar.component(.year, from: lift.performedAt) == calendar.component(.year, from: referenceDate)
        case "Last 90 days":
            guard let cutoff = calendar.date(byAdding: .day, value: -90, to: referenceDate) else { return true }
            return lift.performedAt >= cutoff
        case "This month":
            return calendar.component(.year, from: lift.performedAt) == calendar.component(.year, from: referenceDate) &&
                calendar.component(.month, from: lift.performedAt) == calendar.component(.month, from: referenceDate)
        case "This week":
            return calendar.isDate(lift.performedAt, equalTo: referenceDate, toGranularity: .weekOfYear)
        default:
            return true
        }
    }

    private func remoteLeaderboardEntryMatches(
        _ entry: LeaderboardEntry,
        verificationLevel: VerificationStatus?
    ) -> Bool {
        guard !entry.lift.hasUnavailableStatus else { return false }
        guard let verificationLevel else { return true }
        let evidenceStatus: LiftEvidenceStatus = verificationLevel == .selfReported ? .selfReported : .videoBacked
        return entry.lift.resolvedEvidenceStatus == evidenceStatus
    }

    private func leaderboardEligibleLiftCount(at referenceDate: Date) -> Int {
        if cachedLeaderboardEligibilityLiftsRevision != repository.liftsRevision {
            cachedLeaderboardEligibilityDates = repository.lifts
                .map(\.leaderboardEligibleAt)
                .sorted()
            cachedLeaderboardEligibilityLiftsRevision = repository.liftsRevision
        }

        var lowerBound = 0
        var upperBound = cachedLeaderboardEligibilityDates.count
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound) / 2
            if cachedLeaderboardEligibilityDates[midpoint] <= referenceDate {
                lowerBound = midpoint + 1
            } else {
                upperBound = midpoint
            }
        }
        return lowerBound
    }

    private func cachedVisibleProfileLifts(
        for signature: VisibleProfileLiftsSignature
    ) -> [LiftSubmission]? {
        guard cachedVisibleProfileLiftsSignature == signature else { return nil }
        return cachedVisibleProfileLifts
    }
}

private struct LeaderboardCacheSignature: Equatable {
    let snapshotDate: Date
    let eligibleLiftCount: Int
    let filters: LeaderboardFilters
    let verifiedOnly: Bool
    let currentUserID: UUID
    let liftsRevision: Int
    let profilesRevision: Int
    let remoteEntriesRevision: Int
}

private struct CurrentUserLiftsSignature: Equatable {
    let currentUserID: UUID
    let liftsRevision: Int
}

private struct VisibleProfileLiftsSignature: Equatable {
    let profileID: UUID
    let viewerID: UUID
    let includeLiftsWithoutVideo: Bool
    let liftsRevision: Int
    let profilesRevision: Int
}

private struct OverallScoreSignature: Equatable {
    let currentUserID: UUID
    let bodyweightPounds: Double
    private let lifts: CurrentUserLiftsSignature

    init(currentUserID: UUID, bodyweightPounds: Double, liftsRevision: Int) {
        self.currentUserID = currentUserID
        self.bodyweightPounds = bodyweightPounds
        self.lifts = CurrentUserLiftsSignature(currentUserID: currentUserID, liftsRevision: liftsRevision)
    }
}

extension CompetitionStore: WorkoutPRLiftSubmitting {
    private func workoutPRSource(
        submissionID: UUID, supplied: WorkoutPRCandidate?, staged: WorkoutPRCandidate?
    ) throws -> WorkoutPRCandidate? {
        let queued = repository.pendingWorkoutPRSubmissions.first {
            $0.submissionID == submissionID || $0.reservedSubmissionID == submissionID
        }?.candidate
        if let source = supplied ?? staged ?? queued {
            for recorded in [staged, queued].compactMap({ $0 }) {
                guard recorded.completedWorkoutID == source.completedWorkoutID,
                      recorded.setID == source.setID, recorded.exerciseSnapshotID == source.exerciseSnapshotID,
                      recorded.exerciseName == source.exerciseName else { throw LiftRankServiceError.permissionDenied }
            }
            return source
        }
        // A legacy workout link by itself cannot identify the source set.
        guard !repository.completedWorkouts.contains(where: { $0.linkedSubmissionIDs.contains(submissionID) }) else {
            throw LiftRankServiceError.permissionDenied
        }
        return nil
    }

    private func resolveWorkoutPR(
        _ candidate: WorkoutPRCandidate, using liftService: any LiftService, submissionID: UUID,
        ownerID: UUID, generation: UUID, submission: LiftSubmission?, staged: StagedLiftVideo?
    ) async throws -> (LiftSubmission, confirmingCurrentProof: Bool) {
        try Task.checkCancellation()
        guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
        if let assetID = staged?.attemptedAssetID,
           let saved = try await liftService.submission(id: submissionID, ownerID: ownerID, viewerID: ownerID),
           let currentAssetID = saved.videoAssetID {
            guard saved.id == submissionID, saved.userID == ownerID, currentAssetID == assetID else {
                throw LiftVideoAttachmentError.alreadyAttached
            }
            // A previous attachment succeeded. Require the exact server binding and receipt
            // before calling media completion in its compare-only path.
            try Task.checkCancellation()
            guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
            let confirmed = try await liftService.publishWorkoutPR(
                candidate, submissionID: submissionID, ownerID: ownerID, submission: nil, expectedCurrentAssetID: assetID
            )
            guard confirmed.videoAssetID == assetID else { throw LiftVideoAttachmentError.alreadyAttached }
            return (confirmed, true)
        }
        if let prepareForPRSharing, !(await prepareForPRSharing(candidate.completedWorkoutID, ownerID)) {
            throw LiftRankServiceError.permissionDenied
        }
        try Task.checkCancellation()
        guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
        let saved = try await liftService.publishWorkoutPR(
            candidate, submissionID: submissionID, ownerID: ownerID, submission: submission, expectedCurrentAssetID: nil
        )
        return (saved, false)
    }

    func resumeWorkoutPRVideo(submissionID: UUID, candidate: WorkoutPRCandidate, videoURL: URL?) async throws {
        _ = try await resumeLiftVideo(submissionID: submissionID, localURL: videoURL, workoutPR: candidate)
    }

    var pendingLiftVideos: [PendingLiftVideo] {
        mediaUploadService?.pendingLiftVideos(ownerID: repository.currentProfile.id) ?? []
    }

    func stagedWorkoutPRVideos() -> [StagedWorkoutPRVideo] {
        mediaUploadService?.stagedWorkoutPRVideos(ownerID: repository.currentProfile.id) ?? []
    }

    func clearLiftVideoRecovery(ownerID: UUID) {
        mediaUploadService?.clearLiftVideoRecovery(ownerID: ownerID, liftID: nil)
    }

    @discardableResult
    func resumeLiftVideo(
        submissionID: UUID, localURL: URL? = nil, canInsertUnconfirmedLift: Bool = false,
        workoutPR: WorkoutPRCandidate? = nil
    ) async throws -> LiftSubmission {
        guard let mediaUploadService, let liftService else { throw LiftRankServiceError.configurationMissing }
        let ownerID = repository.currentProfile.id
        let generation = submissionAccountGeneration
        let unavailable = LiftRankServiceError.server("Lift status unavailable. Refresh the submission before retrying the video.")
        let staged = try mediaUploadService.stagedLiftVideo(ownerID: ownerID, liftID: submissionID)
        let verified: LiftSubmission
        var confirmingCurrentProof = false
        if let sourcePR = try workoutPRSource(submissionID: submissionID, supplied: workoutPR, staged: staged?.workoutPR) {
            let draft = canInsertUnconfirmedLift && staged?.liftWasConfirmed == false ? staged?.submission : nil
            (verified, confirmingCurrentProof) = try await resolveWorkoutPR(
                sourcePR, using: liftService, submissionID: submissionID, ownerID: ownerID, generation: generation,
                submission: draft, staged: staged
            )
        } else if let saved = try await liftService.submission(id: submissionID, ownerID: ownerID, viewerID: ownerID) {
            verified = saved
        } else if let staged, !staged.liftWasConfirmed, canInsertUnconfirmedLift {
            guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
            verified = try await liftService.submit(staged.submission)
        } else {
            throw unavailable
        }
        guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
        guard verified.id == submissionID, verified.userID == ownerID, !verified.hasUnavailableStatus,
              confirmingCurrentProof || (staged.map { matchesReservedSubmission(verified, original: $0.submission) } ?? true)
        else { throw unavailable }
        if staged != nil { try mediaUploadService.confirmStagedLiftVideo(ownerID: ownerID, liftID: submissionID) }
        let source = confirmingCurrentProof ? nil : localURL.flatMap { url in
            staged != nil && !FileManager.default.fileExists(atPath: url.path) ? nil : url
        }
        let asset = try await mediaUploadService.resumeLiftVideo(
            localURL: source, liftID: submissionID, ownerID: ownerID, currentAssetID: verified.videoAssetID, progress: { _ in }
        )
        guard isCurrentSubmissionAccount(ownerID, generation: generation) else { throw LiftRankServiceError.sessionExpired }
        guard asset.ownerID == ownerID else { throw LiftVideoAttachmentError.unconfirmed }
        var lift = verified
        lift.videoAssetID = asset.id
        lift.evidenceStatus = .videoBacked
        lift.verificationStatus = .videoVerified
        lift.localVideoURL = nil
        lift.remoteVideoURL = nil
        upsert(lift, refreshAchievements: false)
        scheduleAchievementRefresh()
        return lift
    }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?
    ) async -> LiftSubmission? {
        await submitWorkoutPR(
            candidate: candidate, exercise: exercise, workout: workout, profile: profile, videoURL: videoURL,
            reservedSubmissionID: nil
        )
    }

    func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?,
        reservedSubmissionID: UUID
    ) async -> LiftSubmission? {
        await submitWorkoutPR(
            candidate: candidate, exercise: exercise, workout: workout, profile: profile, videoURL: videoURL,
            reservedSubmissionID: Optional(reservedSubmissionID)
        )
    }

    private func submitWorkoutPR(
        candidate: WorkoutPRCandidate,
        exercise: Exercise,
        workout: CompletedWorkout,
        profile: UserProfile,
        videoURL: URL?,
        reservedSubmissionID: UUID?
    ) async -> LiftSubmission? {
        guard repository.currentProfile.id == profile.id else { return nil }
        let bodyweight = workout.bodyweight ?? profile.bodyweightPounds
        let bodyweightPounds = workout.unit == .kilograms
            ? RankingCalculator.kilogramsToPounds(bodyweight)
            : bodyweight
        return await submitLift(
            exercise: exercise,
            weight: candidate.weight,
            unit: candidate.unit,
            reps: candidate.repetitions,
            isActual: candidate.repetitions == 1,
            bodyweight: bodyweightPounds,
            date: workout.completedAt,
            gymID: workout.gymID ?? profile.primaryGymID,
            equipment: .raw,
            visibility: .publicLift,
            videoURL: videoURL,
            caption: "PR from \(workout.name): \(candidate.exerciseName) \(MeasurementFormatting.recordedLiftSetText(weight: candidate.weight, unit: candidate.unit, repetitions: candidate.repetitions))",
            requestVerification: videoURL != nil,
            reservedSubmissionID: reservedSubmissionID,
            workoutPR: candidate
        )
    }
}
