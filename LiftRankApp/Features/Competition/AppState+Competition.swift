import Foundation

@MainActor
extension AppState {
    func publicTotalRank(for athleteID: UUID) async throws -> Int? {
        let viewer = currentProfile.id
        let generation = remotePresentationGeneration
        let board = try await serviceContainer.leaderboards.verifiedTotalStandings(viewerID: viewer)
        guard viewer == currentProfile.id, generation == remotePresentationGeneration,
              !isBlocked(athleteID), !Task.isCancelled else { throw CancellationError() }
        return board.first { $0.id == athleteID }?.rank
    }

    var powerliftingTotal: Double {
        competitionStore.powerliftingTotal
    }

    var relativeTotal: Double {
        competitionStore.relativeTotal
    }

    var overallScore: Double {
        competitionStore.overallScore
    }

    var earnedExperienceLevel: ExperienceLevel {
        RankingFormatting.earnedExperienceLevel(
            relativeTotal: relativeTotal,
            verifiedLiftCount: competitiveStatistics.verifiedLiftCount
        )
    }

    var earnedExperienceDescription: String {
        RankingFormatting.earnedExperienceDescription(
            relativeTotal: relativeTotal,
            verifiedLiftCount: competitiveStatistics.verifiedLiftCount
        )
    }

    func leaderboardSnapshotDate(referenceDate: Date = .now) -> Date {
        competitionStore.leaderboardSnapshotDate(referenceDate: referenceDate)
    }

    func nextLeaderboardUpdateDate(referenceDate: Date = .now) -> Date {
        competitionStore.nextLeaderboardUpdateDate(referenceDate: referenceDate)
    }

    func leaderboardEntries(referenceDate: Date = .now) -> [LeaderboardEntry] {
        competitionStore.leaderboardEntries(referenceDate: referenceDate)
    }

    var isLeaderboardRequestPending: Bool {
        competitionStore.isLeaderboardRequestPending
    }

    var leaderboardRequestKey: String {
        let filters = leaderboardFilters
        let exerciseID = filters.exerciseID ?? "all"
        let rankingType = filters.rankingType.rawValue
        let gymID = filters.gymID?.uuidString ?? ""
        let city = filters.city ?? ""
        let state = filters.state ?? ""
        let country = filters.country ?? ""
        let ageGroup = filters.ageGroup ?? ""
        let sexCategory = filters.sexCategory?.rawValue ?? ""
        let weightClassID = filters.weightClassID ?? ""
        let repetitionCount = filters.repetitionCount.map { String($0) } ?? ""
        let experienceLevel = filters.experienceLevel?.rawValue ?? ""
        let verificationLevel = filters.verificationLevel?.rawValue ?? ""
        let timeRange = filters.timeRange
        let verificationFilter = verifiedOnly ? "verified" : "all"
        return [
            exerciseID,
            rankingType,
            gymID,
            city,
            state,
            country,
            ageGroup,
            sexCategory,
            weightClassID,
            repetitionCount,
            experienceLevel,
            verificationLevel,
            timeRange,
            verificationFilter
        ].joined(separator: "|")
    }

    func refreshLeaderboard(force: Bool = false) async {
        guard isAuthenticated || isDemoMode else { return }
        await competitionStore.refreshLeaderboard(force: force)
    }

    func refreshCurrentUserTotalRanking(force: Bool = false) async {
        guard isAuthenticated || isDemoMode else { return }
        await competitionStore.refreshCurrentUserTotalEntry(force: force)
    }

    func refreshProductionLifts(force: Bool = false) async {
        guard isAuthenticated, !isDemoMode else { return }
        await competitionStore.refreshProductionData(force: force)
    }

    func selectLeaderboardExercise(_ exerciseID: String?) {
        competitionStore.selectLeaderboardExercise(exerciseID)
    }

    func normalizeLeaderboardFilters() {
        competitionStore.normalizeFilters()
    }

    func submitLift(exercise: Exercise, weight: Double, unit: UnitSystem, reps: Int, isActual: Bool, bodyweight: Double, date: Date, gymID: UUID?, equipment: EquipmentType, visibility: LiftVisibility, videoURL: URL?, caption: String, requestVerification: Bool, reservedSubmissionID: UUID? = nil) async -> LiftSubmission? {
        guard CommunityContentPolicy.allows(caption) else {
            accountMessage = CommunityContentPolicy.rejectionMessage
            Haptics.warning()
            return nil
        }
        let submission = await competitionStore.submitLift(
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
        )
        if submission == nil {
            accountMessage = "The lift could not be submitted. Check your connection, then try again."
            Haptics.warning()
        } else {
            if let submission { shareTopLiftIfEnabled(submission) }
            if videoURL != nil, submission?.evidenceStatus != .videoBacked {
                accountMessage = "The lift was saved as self-reported, but the video upload did not finish."
            }
            Haptics.success()
        }
        return submission
    }

    func removeSubmission(_ lift: LiftSubmission) async -> String? {
        do {
            try await competitionStore.removeSubmission(lift)
            Haptics.success()
            return nil
        } catch {
            Haptics.warning()
            return error.localizedDescription
        }
    }

}
