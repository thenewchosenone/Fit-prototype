import Foundation
import Supabase

// MARK: - Lift submissions and lift moderation actions

private struct LiftVoteParameters: Encodable {
    let liftID: UUID
    let voteValue: Int?
    enum CodingKeys: String, CodingKey {
        case liftID = "lift_id"
        case voteValue = "vote_value"
    }
}

private struct LiftReportParameters: Encodable {
    let liftID: UUID
    let reportReason: String
    let reportNote: String
    enum CodingKeys: String, CodingKey {
        case liftID = "lift_id"
        case reportReason = "report_reason"
        case reportNote = "report_note"
    }
}

private struct LiftSubmissionQueryParameters: Encodable {
    let targetUserID: UUID?
    let targetIDs: [UUID]?
    let pageLimit: Int
    let pageOffset: Int

    enum CodingKeys: String, CodingKey {
        case targetUserID = "target_user_id"
        case targetIDs = "target_ids"
        case pageLimit = "page_limit"
        case pageOffset = "page_offset"
    }
}

@MainActor
final class SupabaseLiftService: LiftService {
    private let client: SupabaseClient
    private let submissionFetch: PostgrestClient.FetchHandler

    init(
        client: SupabaseClient,
        submissionFetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) {
        self.client = client
        self.submissionFetch = submissionFetch
    }

    func publishWorkoutPR(
        _ candidate: WorkoutPRCandidate, submissionID: UUID, ownerID: UUID, submission: LiftSubmission?,
        expectedCurrentAssetID: UUID?
    ) async throws -> LiftSubmission {
        struct Parameters: Encodable {
            let targetLiftID: UUID
            let candidate: WorkoutPRCandidate
            let submission: CompetitiveLiftInsertDTO?
            let expectedCurrentAssetID: UUID?

            enum CodingKeys: String, CodingKey {
                case targetLiftID = "target_lift_id"
                case workoutID = "target_workout_id"
                case setID = "target_set_id"
                case exerciseSnapshotID = "expected_exercise_snapshot_id"
                case exerciseName = "expected_exercise_name"
                case submission
                case expectedCurrentAssetID = "expected_current_asset_id"
            }

            func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(targetLiftID, forKey: .targetLiftID)
                try fields.encode(candidate.completedWorkoutID, forKey: .workoutID)
                try fields.encode(candidate.setID, forKey: .setID)
                try fields.encode(candidate.exerciseSnapshotID, forKey: .exerciseSnapshotID)
                try fields.encode(candidate.exerciseName, forKey: .exerciseName)
                // An explicit null checks an existing binding without allowing an insert.
                try fields.encode(submission, forKey: .submission)
                try fields.encodeIfPresent(expectedCurrentAssetID, forKey: .expectedCurrentAssetID)
            }
        }
        if let submission, submission.id != submissionID || submission.userID != ownerID {
            throw LiftRankServiceError.permissionDenied
        }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: submissionFetch)
            let params = Parameters(
                targetLiftID: submissionID, candidate: candidate,
                submission: submission.map(CompetitiveLiftInsertDTO.init(submission:)),
                expectedCurrentAssetID: expectedCurrentAssetID
            )
            let receipt: UUID = try await database.rpc("publish_workout_pr_v1", params: params).execute().value
            guard receipt == submissionID,
                  let saved = try await submissions(ids: [receipt], database: database, viewerID: ownerID)
                    .first(where: { $0.id == receipt && $0.userID == ownerID }) else {
                throw LiftRankServiceError.server("The saved lift could not be confirmed.")
            }
            return saved
        } catch let error as LiftRankServiceError {
            throw error
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func comparisonRecords(with userID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        do { return try await comparisonRecords(with: userID, viewerID: client.auth.session.user.id) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func comparisonRecords(with userID: UUID, viewerID: UUID) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await comparisonRecords(with: userID, viewerID: viewerID, database: database)
        }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func rivalComparison(firstID: UUID, secondID: UUID, viewerID: UUID) async throws -> [RivalComparisonRecord] {
        struct Response: Decodable { let records: [RivalComparisonRecord] }
        let participants = Set([firstID, secondID])
        guard participants.count == 2 else { throw LiftRankServiceError.invalidInput("Choose two different athletes.") }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let response: Response = try await database.rpc(
                "get_rival_comparison_v1", params: ["first_athlete_id": firstID, "second_athlete_id": secondID]
            ).execute().value
            guard response.records.allSatisfy({ $0.isValid(for: participants, viewerID: viewerID) }) else {
                throw LiftRankServiceError.server("The shared comparison records could not be read.")
            }
            return response.records
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func savedComparisons(viewerID: UUID, after: UUID?) async throws -> SavedComparisonPage {
        let pageSize = 25
        struct Parameters: Encodable {
            let after_target_id: UUID?
            let page_size: Int
        }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let page: SavedComparisonPage = try await database.rpc(
                "list_saved_lift_comparisons_v1", params: Parameters(after_target_id: after, page_size: pageSize)
            ).execute().value
            let ids = page.items.map { $0.id.uuidString }
            guard Self.validRevision(page.revision), Set(ids).count == ids.count, ids == ids.sorted(),
                  page.items.count <= pageSize, page.items.allSatisfy({ $0.id != viewerID && $0.settings.isValid }),
                  after.map({ cursor in ids.first.map { $0 > cursor.uuidString } ?? true }) ?? true,
                  page.nextTargetID.map({ $0 == page.items.last?.id && page.items.count == pageSize }) ?? true else {
                throw LiftRankServiceError.server("Saved comparisons could not be read.")
            }
            return page
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func savedComparison(viewerID: UUID, targetID: UUID) async throws -> SavedComparisonBookmark {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let response: SavedComparisonBookmark = try await database.rpc(
                "get_saved_lift_comparison_v1", params: ["target_athlete_id": targetID]
            ).execute().value
            guard Self.validRevision(response.revision),
                  response.bookmark.map({ $0.id == targetID && targetID != viewerID && $0.settings.isValid }) ?? true else {
                throw LiftRankServiceError.server("Saved comparison could not be read.")
            }
            return response
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func updateSavedComparison(
        viewerID: UUID, targetID: UUID, revision: String, settings: SavedComparisonSettings?
    ) async throws {
        struct Parameters: Encodable {
            let expected_revision: String
            let target_athlete_id: UUID
            let action: String
            let settings: SavedComparisonSettings?
        }
        struct Response: Decodable { let status: String; let revision: String }
        guard targetID != viewerID, Self.validRevision(revision), settings?.isValid ?? true else {
            throw LiftRankServiceError.invalidInput("Check your comparison settings and try again.")
        }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let response: Response = try await database.rpc(
                "mutate_saved_lift_comparison_v1",
                params: Parameters(expected_revision: revision, target_athlete_id: targetID,
                                   action: settings == nil ? "remove" : "save", settings: settings)
            ).execute().value
            guard response.status == "applied", Self.validRevision(response.revision) else {
                throw LiftRankServiceError.server("Saved comparisons changed. Review the latest settings before trying again.")
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private static func validRevision(_ revision: String) -> Bool {
        guard let value = Int64(revision), value >= 0 else { return false }
        return String(value) == revision
    }

    func comparisonRecords(
        with userID: UUID, viewerID: UUID, database: PostgrestClient
    ) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        do {
            let response: ComparisonResponseDTO = try await database.rpc(
                "get_lift_comparison_records", params: ["target_user_id": userID]
            ).execute().value
            return try await hydrateComparison(response, targetID: userID, viewerID: viewerID, database: database)
        } catch let error as PostgrestError where error.code == "42501" {
            throw LiftRankServiceError.permissionDenied
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func headToHeadComparison(
        targetID: UUID, viewerID: UUID, viewerIsFirst: Bool, settings: SavedComparisonSettings?
    ) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        struct Parameters: Encodable {
            let left_athlete_id: UUID
            let right_athlete_id: UUID
            let range_start: Date?
            let range_end: Date?
        }
        let function = "get_lift_comparison_pair_v2"
        guard targetID != viewerID, settings?.isValid ?? true else {
            throw LiftRankServiceError.invalidInput("Choose a different athlete and a valid comparison date range.")
        }
        let params = Parameters(left_athlete_id: viewerIsFirst ? viewerID : targetID,
                                right_athlete_id: viewerIsFirst ? targetID : viewerID,
                                range_start: settings?.rangeStartUTC, range_end: settings?.rangeEndUTC)
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            do {
                let data: ComparisonPairDTO = try await database.rpc(function, params: params).execute().value
                let response = try data.response(viewerID: viewerID, targetID: targetID, viewerIsFirst: viewerIsFirst,
                                                 rangeStart: params.range_start, rangeEnd: params.range_end)
                return try await hydrateComparison(response, targetID: targetID, viewerID: viewerID, database: database)
            } catch let error as PostgrestError where Self.missingComparisonPair(error, function: function) {
                guard params.range_start == nil, params.range_end == nil else {
                    throw LiftRankServiceError.server("Comparisons with a date range are unavailable.")
                }
                return try await comparisonRecords(with: targetID, viewerID: viewerID, database: database)
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private static func missingComparisonPair(_ error: PostgrestError, function: String) -> Bool {
        error.code == "PGRST202" && error.message.range(
            of: #"^Could not find (?:the function )?public\."# + function + #"\([^)]*\)(?: function)? in the schema cache$"#,
            options: .regularExpression
        ) != nil
    }

    private func hydrateComparison(
        _ response: ComparisonResponseDTO, targetID: UUID, viewerID: UUID, database: PostgrestClient
    ) async throws -> (lifts: [LiftSubmission], workoutSetsShared: Bool) {
        let participants = Set([viewerID, targetID])
        guard response.records.allSatisfy({ participants.contains($0.userID) }) else {
            throw LiftRankServiceError.permissionDenied
        }
        let submissions = Dictionary(grouping: response.records.filter { $0.source == .publicSubmission }, by: \.id)
        let ids = submissions.keys.sorted { $0.uuidString < $1.uuidString }
        var confirmed: [UUID: ComparisonSubmissionDTO] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            let requested = Set(batch)
            let rows: [ComparisonSubmissionDTO] = try await database.from("lift_submissions")
                .select(ComparisonSubmissionDTO.columns)
                .in("id", values: batch.map(\.uuidString))
                .execute().value
            guard rows.allSatisfy({ row in
                requested.contains(row.id) && submissions[row.id]?.allSatisfy { $0.userID == row.userID } == true
            }) else {
                throw LiftRankServiceError.permissionDenied
            }
            for row in rows {
                guard confirmed.updateValue(row, forKey: row.id) == nil else {
                    throw LiftRankServiceError.permissionDenied
                }
            }
        }
        try Task.checkCancellation()
        let records = try response.records.compactMap { record -> LiftSubmission? in
            switch record.source {
            case .publicSubmission:
                guard let row = confirmed[record.id], let evidence = row.supportedEvidence(for: record) else { return nil }
                return try record.submission(evidence: evidence, isActualOneRepMax: row.isActualOneRepMax)
            case .sharedWorkoutSet:
                guard record.userID == viewerID || response.workoutSetsShared else { return nil }
                return try record.submission()
            case nil:
                return nil
            }
        }
        return (records, response.workoutSetsShared)
    }

    func submissions() async throws -> [LiftSubmission] {
        do { return try await submissions(viewerID: client.auth.session.user.id) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func submissions(viewerID: UUID) async throws -> [LiftSubmission] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let pageSize = 500
            let recentRows: [CompetitiveLiftDTO] = try await database
                .from("lift_submissions")
                .select(CompetitiveLiftDTO.readableColumns)
                .order("performed_at", ascending: false)
                .order("id")
                .limit(pageSize)
                .execute()
                .value
            let ownSubmissions = try await profileSubmissions(for: viewerID, viewerID: viewerID, database: database)
            var seenIDs = Set<UUID>()
            let recentSubmissions = try await restrictingVideoPlayback(
                recentRows.filter { $0.userID != viewerID }.compactMap { $0.submission(visibleTo: viewerID) },
                database: database
            )
            return (ownSubmissions + recentSubmissions).filter {
                seenIDs.insert($0.id).inserted
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func submissions(forUserID userID: UUID) async throws -> [LiftSubmission] {
        let viewerID = try? await client.auth.session.user.id
        if let viewerID { return try await submissions(forUserID: userID, viewerID: viewerID) }
        return try await profileSubmissions(for: userID, viewerID: nil, database: client.schema("public"))
    }

    func submissions(forUserID userID: UUID, viewerID: UUID) async throws -> [LiftSubmission] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await profileSubmissions(for: userID, viewerID: viewerID, database: database)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func profileSubmissions(for userID: UUID, viewerID: UUID?, database: PostgrestClient) async throws -> [LiftSubmission] {
        do {
            let pageSize = 500
            var submissions: [LiftSubmission] = []
            var offset = 0
            while true {
                let page: [CompetitiveLiftDTO] = try await database
                    .from("lift_submissions")
                    .select(CompetitiveLiftDTO.readableColumns)
                    .eq("user_id", value: userID)
                    .order("performed_at", ascending: false)
                    .order("id")
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                submissions.append(contentsOf: page.filter { $0.userID == userID }.compactMap { $0.submission(visibleTo: viewerID) })
                guard page.count == pageSize else { break }
                offset += pageSize
            }
            return try await restrictingVideoPlayback(submissions, database: database)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func submission(id: UUID, ownerID: UUID, viewerID: UUID) async throws -> LiftSubmission? {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await submissions(ids: [id], database: database, viewerID: viewerID)
                .first { $0.id == id && $0.userID == ownerID }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func submissions(ids: [UUID], database: PostgrestClient? = nil, viewerID: UUID? = nil) async throws -> [LiftSubmission] {
        guard !ids.isEmpty else { return [] }
        do {
            let rows: [CompetitiveLiftDTO] = try await (database ?? client.schema("public"))
                .from("lift_submissions")
                .select(CompetitiveLiftDTO.readableColumns)
                .in("id", values: ids.map(\.uuidString))
                .execute()
                .value
            return try await restrictingVideoPlayback(rows.compactMap { $0.submission(visibleTo: viewerID) }, database: database)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func restrictingVideoPlayback(
        _ submissions: [LiftSubmission], database: PostgrestClient? = nil
    ) async throws -> [LiftSubmission] {
        let assetIDs = Array(Set(submissions.compactMap(\.videoAssetID)))
        guard !assetIDs.isEmpty else { return submissions }
        let permitted: [UUID] = try await (database ?? client.schema("public")).rpc(
            "get_playable_lift_media_ids", params: ["asset_ids": assetIDs]
        ).execute().value
        let allowed = Set(permitted)
        return submissions.map { submission in
            var visible = submission
            if let assetID = visible.videoAssetID, !allowed.contains(assetID) {
                visible.videoAssetID = nil
            }
            return visible
        }
    }

    func submit(_ submission: LiftSubmission) async throws -> LiftSubmission {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: submission.userID, fetch: submissionFetch)
            let row: CompetitiveLiftDTO = try await database
                .from("lift_submissions")
                .insert(CompetitiveLiftInsertDTO(submission: submission))
                .select(CompetitiveLiftDTO.readableColumns)
                .single()
                .execute()
                .value
            guard row.id == submission.id, row.userID == submission.userID, let saved = row.submission else {
                throw LiftRankServiceError.server("The saved lift could not be confirmed.")
            }
            return saved
        } catch let error as PostgrestError where error.code == "23505" {
            do {
                guard let saved = try await submissions(ids: [submission.id]).first,
                      saved.userID == submission.userID else { throw error }
                return saved
            } catch {
                throw SupabaseServiceErrorMapper.map(error)
            }
        }
        catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func removeSubmission(id: UUID) async throws {
        do {
            try await client.functions.invoke(
                "remove-lift-submission",
                options: FunctionInvokeOptions(body: ["submission_id": id.uuidString])
            )
        } catch let error as LiftRankServiceError {
            throw error
        } catch {
            throw SupabaseServiceErrorMapper.map(error)
        }
    }

    func vote(liftID: UUID, vote: LiftVoteValue?) async throws {
        do {
            try await client.rpc("vote_on_lift", params: LiftVoteParameters(liftID: liftID, voteValue: vote?.rawValue)).execute()
        }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func report(liftID: UUID, reason: LiftReportReason, note: String) async throws {
        do {
            try await client.rpc(
                "report_lift",
                params: LiftReportParameters(liftID: liftID, reportReason: reason.rawValue, reportNote: note)
            ).execute()
        }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }
}

private struct CompetitiveLiftInsertDTO: Encodable {
    let id: UUID
    let userID: UUID
    let exerciseID: String
    let gymID: String?
    let weight: Double
    let unit: String
    let reps: Int
    let bodyweight: Double
    let visibility: String
    let verification: String
    let caption: String
    let performedAt: Date
    let equipmentType: String
    let variation: String
    let repetitions: Int
    let isActualOneRepMax: Bool
    let leaderboardEligibleAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, weight, unit, reps, bodyweight, visibility, verification, caption, repetitions, variation
        case equipmentType = "equipment_type"
        case userID = "user_id"
        case exerciseID = "exercise_id"
        case gymID = "gym_id"
        case performedAt = "performed_at"
        case isActualOneRepMax = "is_actual_one_rep_max"
        case leaderboardEligibleAt = "leaderboard_eligible_at"
    }

    init(submission: LiftSubmission) {
        equipmentType = submission.equipmentType.rawValue
        variation = submission.variation
        id = submission.id
        userID = submission.userID
        exerciseID = submission.competitiveMovement?.canonicalExerciseID ?? submission.exerciseID
        gymID = submission.gymID?.uuidString
        weight = submission.weight
        unit = submission.unit.shortLabel
        reps = submission.repetitions
        bodyweight = submission.bodyweightAtLift
        visibility = submission.visibility.rawValue
        verification = "Self Reported"
        caption = submission.caption
        performedAt = submission.performedAt
        repetitions = submission.repetitions
        isActualOneRepMax = submission.isActualOneRepMax
        leaderboardEligibleAt = submission.leaderboardEligibleAt == .distantPast ? nil : submission.leaderboardEligibleAt
    }
}

struct CompetitiveLiftDTO: Decodable {
    // Production restricts bodyweight columns; wildcard reads fail even for owners.
    static let readableColumns = [
        "id,user_id,exercise_id,gym_id,weight,unit,reps,visibility,verification,caption",
        "performed_at,created_at,repetitions,is_actual_one_rep_max,competitive_movement",
        "evidence_status,moderation_status,weight_per_hand,leaderboard_eligible_at,updated_at,video_asset_id",
        "approved_evidence_storage_path,pending_evidence_storage_path,evidence_storage_path,review_status,evidence_public,equipment_type,variation"
    ].joined(separator: ",")

    let id: UUID
    let userID: UUID
    let exerciseID: String
    let gymID: String?
    let weight: Double
    let unit: String
    let reps: Int
    let bodyweight: Double?
    let visibility: String
    let verification: String
    let caption: String
    let performedAt: Date
    let createdAt: Date
    let repetitions: Int
    let isActualOneRepMax: Bool
    let competitiveMovement: String?
    let evidenceStatus: String
    let moderationStatus: String
    let weightPerHand: Bool
    let leaderboardEligibleAt: Date?
    let updatedAt: Date
    let videoAssetID: UUID?
    var approvedEvidenceStoragePath: String? = nil
    var pendingEvidenceStoragePath: String? = nil
    var evidenceStoragePath: String? = nil
    var reviewStatus: String? = nil
    var evidencePublic: Bool? = nil
    var equipmentType: String? = nil
    var variation: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, weight, unit, reps, bodyweight, visibility, verification, caption, repetitions, variation
        case equipmentType = "equipment_type"
        case userID = "user_id"
        case exerciseID = "exercise_id"
        case gymID = "gym_id"
        case performedAt = "performed_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case isActualOneRepMax = "is_actual_one_rep_max"
        case competitiveMovement = "competitive_movement"
        case evidenceStatus = "evidence_status"
        case moderationStatus = "moderation_status"
        case weightPerHand = "weight_per_hand"
        case leaderboardEligibleAt = "leaderboard_eligible_at"
        case videoAssetID = "video_asset_id"
        case approvedEvidenceStoragePath = "approved_evidence_storage_path"
        case pendingEvidenceStoragePath = "pending_evidence_storage_path"
        case evidenceStoragePath = "evidence_storage_path"
        case reviewStatus = "review_status"
        case evidencePublic = "evidence_public"
    }

    func submission(visibleTo viewerID: UUID?) -> LiftSubmission? {
        guard let submission, !submission.hasUnavailableStatus || userID == viewerID else { return nil }
        return submission
    }

    static func statuses(evidence rawEvidence: String, moderation rawModeration: String, review: String?) -> (LiftEvidenceStatus, LiftModerationStatus) {
        let evidence = LiftEvidenceStatus(rawValue: rawEvidence) ?? .unavailable
        let recognizedReview = review.map { ["pending", "approved", "disputed", "rejected"].contains($0.lowercased()) } ?? true
        let moderation = recognizedReview ? LiftModerationStatus(rawValue: rawModeration) ?? .unavailable : .unavailable
        return (evidence, moderation)
    }

    var submission: LiftSubmission? {
        guard let audience = LiftVisibility(rawValue: visibility) else { return nil }
        let (evidence, moderation) = Self.statuses(evidence: evidenceStatus, moderation: moderationStatus, review: reviewStatus)
        let legacyReviewStatus = reviewStatus?.lowercased()
        let statusUnavailable = evidence == .unavailable || moderation == .unavailable
        let gymID = gymID.flatMap(UUID.init(uuidString:))
        let movement = competitiveMovement.flatMap(CompetitiveMovement.init(rawValue:))
        let liftUnit: UnitSystem = unit == "kg" ? .kilograms : .pounds
        let bodyweight = bodyweight ?? 0
        let weightPounds = liftUnit == .pounds ? weight : RankingCalculator.kilogramsToPounds(weight)
        let estimatedOneRepMax = isActualOneRepMax
            ? weightPounds
            : RankingCalculator.epleyOneRepMax(weight: weightPounds, repetitions: repetitions)

        return LiftSubmission(
            id: id,
            userID: userID,
            exerciseID: exerciseID,
            exerciseName: movement?.title ?? exerciseID,
            weight: weight,
            unit: liftUnit,
            normalizedWeightKilograms: liftUnit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight),
            repetitions: repetitions,
            isActualOneRepMax: isActualOneRepMax,
            estimatedOneRepMax: estimatedOneRepMax,
            bodyweightAtLift: bodyweight,
            bodyweightMultiple: bodyweight > 0 ? weightPounds / bodyweight : 0,
            equipmentType: equipmentType.flatMap(EquipmentType.init(rawValue:)) ?? .raw,
            variation: variation ?? movement?.title ?? exerciseID,
            gymID: gymID,
            performedAt: performedAt,
            localVideoURL: nil,
            remoteVideoURL: nil,
            caption: caption,
            verificationStatus: statusUnavailable ? .selfReported
                : VerificationStatus(rawValue: verification) ?? (evidence == .videoBacked ? .videoVerified : .selfReported),
            visibility: audience,
            leaderboardEligibleAt: leaderboardEligibleAt ?? .distantFuture,
            createdAt: createdAt,
            updatedAt: updatedAt,
            competitiveMovement: movement,
            evidenceStatus: evidence,
            moderationStatus: moderation,
            videoAssetID: statusUnavailable ? nil : videoAssetID,
            weightPerHand: weightPerHand,
            hasProtectedEvidence: statusUnavailable || evidence != .selfReported ||
                videoAssetID != nil ||
                !(approvedEvidenceStoragePath ?? "").isEmpty ||
                !(pendingEvidenceStoragePath ?? "").isEmpty ||
                !(evidenceStoragePath ?? "").isEmpty ||
                legacyReviewStatus == "approved" ||
                evidencePublic == true
        )
    }
}

private struct ComparisonPairDTO: Decodable {
    struct Slot: Decodable {
        let athlete_id: UUID
        let workout_sets_shared: Bool?
        let records: [ComparisonRecordDTO]
    }

    let viewer_id: UUID
    let unit: String
    let range_start: Date?
    let range_end: Date?
    let left: Slot
    let right: Slot

    func response(viewerID: UUID, targetID: UUID, viewerIsFirst: Bool, rangeStart: Date?, rangeEnd: Date?) throws -> ComparisonResponseDTO {
        let (own, other) = viewerIsFirst ? (left, right) : (right, left)
        guard viewer_id == viewerID, unit == "kg", range_start == rangeStart, range_end == rangeEnd,
              own.athlete_id == viewerID, other.athlete_id == targetID, own.workout_sets_shared == nil,
              let shared = other.workout_sets_shared,
              [own, other].allSatisfy({ slot in
                  slot.records.allSatisfy { record in
                      guard let source = record.source, let evidence = record.evidence,
                            ["video_backed", "self_reported", "unknown"].contains(evidence),
                            record.userID == slot.athlete_id,
                            rangeStart.map({ record.performedAt >= $0 }) ?? true,
                            rangeEnd.map({ record.performedAt < $0 }) ?? true else { return false }
                      switch source {
                      case .publicSubmission: return record.rankingEligibility == "unknown"
                      case .sharedWorkoutSet:
                          return record.rankingEligibility == "ineligible" && evidence == "unknown"
                              && (slot.athlete_id == viewerID || shared)
                      }
                  }
              }) else {
            throw LiftRankServiceError.server("The shared comparison response could not be read.")
        }
        return .init(records: own.records + other.records, workoutSetsShared: shared)
    }
}

private struct ComparisonResponseDTO: Decodable {
    let records: [ComparisonRecordDTO]
    let workoutSetsShared: Bool
    enum CodingKeys: String, CodingKey {
        case records
        case workoutSetsShared = "workout_sets_shared"
    }
}

// The comparison RPC returns only permitted set fields, never workout snapshots.
private struct ComparisonRecordDTO: Decodable {
    enum Source: String {
        case publicSubmission = "Public lift submission"
        case sharedWorkoutSet = "Shared workout set"
    }

    let id: UUID
    let userID: UUID
    let exerciseID: String
    let exerciseName: String
    let kilograms: Double
    let reps: Int
    let equipment: String
    let variation: String
    let perHand: Bool
    let performedAt: Date
    let sourceLabel: String
    let evidence: String?
    let rankingEligibility: String?
    var source: Source? { Source(rawValue: sourceLabel) }

    enum CodingKeys: String, CodingKey {
        case id, kilograms, reps, equipment, variation
        case sourceLabel = "source"
        case evidence = "evidence_status"
        case rankingEligibility = "ranking_eligibility"
        case userID = "user_id", exerciseID = "exercise_id", exerciseName = "exercise_name"
        case perHand = "per_hand", performedAt = "performed_at"
    }

    func submission(evidence: LiftEvidenceStatus? = nil, isActualOneRepMax: Bool = false) throws -> LiftSubmission {
        guard kilograms.isFinite, kilograms > 0, (1...10).contains(reps),
              let equipmentType = EquipmentType(rawValue: equipment), !variation.isEmpty else {
            throw LiftRankServiceError.server("A shared comparison record could not be read.")
        }
        return LiftSubmission(
            id: id, userID: userID, exerciseID: exerciseID, exerciseName: CompetitiveMovement(rawValue: exerciseName)?.title ?? exerciseName,
            weight: kilograms, unit: .kilograms, normalizedWeightKilograms: kilograms,
            repetitions: reps, isActualOneRepMax: reps == 1 && isActualOneRepMax,
            estimatedOneRepMax: RankingCalculator.kilogramsToPounds(RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps)),
            bodyweightAtLift: 0, bodyweightMultiple: 0, equipmentType: equipmentType,
            variation: variation, gymID: nil, performedAt: performedAt,
            localVideoURL: nil, remoteVideoURL: nil, caption: "",
            verificationStatus: evidence == .videoBacked ? .videoVerified : .selfReported,
            visibility: .publicLift, createdAt: performedAt, updatedAt: performedAt,
            evidenceStatus: evidence, moderationStatus: .clear, weightPerHand: perHand, comparisonSource: sourceLabel
        )
    }
}

private struct ComparisonSubmissionDTO: Decodable {
    static let columns = "id,user_id,exercise_id,weight,unit,repetitions,is_actual_one_rep_max,equipment_type,variation,weight_per_hand,"
        + "performed_at,visibility,evidence_status,moderation_status,review_status"

    let id: UUID
    let userID: UUID
    let exerciseID: String
    let weight: Double
    let unit: String
    let repetitions: Int
    let isActualOneRepMax: Bool
    let equipmentType: String?
    let variation: String?
    let weightPerHand: Bool
    let performedAt: Date
    let visibility: String
    let evidenceStatus: String
    let moderationStatus: String
    let reviewStatus: String?

    enum CodingKeys: String, CodingKey {
        case id, weight, unit, repetitions, variation, visibility
        case userID = "user_id", exerciseID = "exercise_id", equipmentType = "equipment_type"
        case isActualOneRepMax = "is_actual_one_rep_max"
        case weightPerHand = "weight_per_hand", performedAt = "performed_at"
        case evidenceStatus = "evidence_status", moderationStatus = "moderation_status", reviewStatus = "review_status"
    }

    func supportedEvidence(for record: ComparisonRecordDTO) -> LiftEvidenceStatus? {
        guard id == record.id, userID == record.userID, visibility == LiftVisibility.publicLift.rawValue,
              exerciseID == record.exerciseID, repetitions == record.reps, equipmentType == record.equipment,
              variation == record.variation, weightPerHand == record.perHand, performedAt == record.performedAt,
              unit == "kg" || unit == "lb" else { return nil }
        let kilograms = unit == "kg" ? weight : RankingCalculator.poundsToKilograms(weight)
        guard kilograms.isFinite, abs(kilograms - record.kilograms) < 0.000001 else { return nil }
        let (evidence, moderation) = CompetitiveLiftDTO.statuses(
            evidence: evidenceStatus, moderation: moderationStatus, review: reviewStatus
        )
        return evidence != .unavailable && moderation == .clear ? evidence : nil
    }
}
