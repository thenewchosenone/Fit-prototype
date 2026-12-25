import Foundation
import Supabase

// MARK: - Leaderboard feed service

struct LeaderboardParameters: Encodable {
    var exerciseID: String?
    var rankingType: String
    let gymID: UUID?
    let city: String?
    let region: String?
    let country: String?
    let ageBand: String?
    let sexCategory: String?
    let weightMinKG: Double?
    let weightMaxKG: Double?
    let verifiedOnly: Bool?
    let timeRange: String
    let repetitionCount: Int?
    let cityIDFilter: UUID?
    let experienceLevelFilter: String?
    let evidenceFilter: String?

    enum CodingKeys: String, CodingKey {
        case exerciseID = "exercise_id"
        case rankingType = "ranking_type"
        case gymID = "gym_id"
        case city
        case region
        case country
        case ageBand = "age_band"
        case sexCategory = "sex_category"
        case weightMinKG = "weight_min_kg"
        case weightMaxKG = "weight_max_kg"
        case verifiedOnly = "verified_only"
        case timeRange = "time_range"
        case repetitionCount = "repetition_count"
        case cityIDFilter = "city_id_filter"
        case experienceLevelFilter = "experience_level_filter"
        case evidenceFilter = "evidence_filter"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let exerciseID { try container.encode(exerciseID, forKey: .exerciseID) }
        else { try container.encodeNil(forKey: .exerciseID) }
        try container.encode(rankingType, forKey: .rankingType)
        if let gymID { try container.encode(gymID, forKey: .gymID) }
        else { try container.encodeNil(forKey: .gymID) }
        if let city { try container.encode(city, forKey: .city) }
        else { try container.encodeNil(forKey: .city) }
        if let region { try container.encode(region, forKey: .region) }
        else { try container.encodeNil(forKey: .region) }
        if let country { try container.encode(country, forKey: .country) }
        else { try container.encodeNil(forKey: .country) }
        if let ageBand { try container.encode(ageBand, forKey: .ageBand) }
        else { try container.encodeNil(forKey: .ageBand) }
        if let sexCategory { try container.encode(sexCategory, forKey: .sexCategory) }
        else { try container.encodeNil(forKey: .sexCategory) }
        if let weightMinKG { try container.encode(weightMinKG, forKey: .weightMinKG) }
        else { try container.encodeNil(forKey: .weightMinKG) }
        if let weightMaxKG { try container.encode(weightMaxKG, forKey: .weightMaxKG) }
        else { try container.encodeNil(forKey: .weightMaxKG) }
        if let verifiedOnly { try container.encode(verifiedOnly, forKey: .verifiedOnly) }
        try container.encode(timeRange, forKey: .timeRange)
        guard verifiedOnly != nil else { return }
        if let repetitionCount { try container.encode(repetitionCount, forKey: .repetitionCount) }
        else { try container.encodeNil(forKey: .repetitionCount) }
        if let cityIDFilter { try container.encode(cityIDFilter, forKey: .cityIDFilter) }
        else { try container.encodeNil(forKey: .cityIDFilter) }
        if let experienceLevelFilter { try container.encode(experienceLevelFilter, forKey: .experienceLevelFilter) }
        else { try container.encodeNil(forKey: .experienceLevelFilter) }
        if let evidenceFilter { try container.encode(evidenceFilter, forKey: .evidenceFilter) }
        else { try container.encodeNil(forKey: .evidenceFilter) }
    }
}

private struct RankedLiftIDDTO: Codable {
    let rank: Int
    let liftID: UUID
    let userID: UUID
    let rankMovement: Int
    let score: Double
    let bodyweightVisible: Bool

    enum CodingKeys: String, CodingKey {
        case rank
        case score
        case liftID = "lift_id"
        case userID = "user_id"
        case rankMovement = "rank_movement"
        case bodyweightVisible = "bodyweight_visible"
    }
}

struct RivalSeasonDTO: Decodable {
    struct Row: Decodable {
        let track: RivalSeason.Track
        let athlete_id: UUID
        let name: String
        let rank: Int
        let score: Double
        let movement: String?
    }

    let viewer_id: UUID
    let starts_at: Date
    let ends_at: Date
    let as_of: Date
    let standings: [Row]

    func season(for viewerID: UUID) throws -> RivalSeason {
        guard viewer_id == viewerID else { throw LiftRankServiceError.sessionExpired }
        let invalid = LiftRankServiceError.server("Season standings changed. Refresh to try again.")
        guard let month = RivalSeason.calendar.dateInterval(of: .month, for: as_of),
              month.start == starts_at, month.end == ends_at else { throw invalid }
        let groups = Dictionary(grouping: standings, by: \.track)
        let results = try groups.mapValues { rows in
            var ids = Set<UUID>()
            return try rows.map { row -> RivalSeason.Standing in
                guard ids.insert(row.athlete_id).inserted, row.rank > 0, row.score.isFinite, row.score > 0,
                      row.track != .consistency || (row.score <= 31 && row.score.rounded() == row.score) else { throw invalid }
                return .init(id: row.athlete_id, name: row.name, rank: row.rank, score: row.score,
                             movement: row.movement.flatMap(CompetitiveMovement.init(rawValue:)))
            }.sorted { $0.rank < $1.rank }
        }
        return RivalSeason(startsAt: starts_at, endsAt: ends_at, asOf: as_of, results: results)
    }
}

@MainActor
final class SupabaseLeaderboardService: LeaderboardService {
    private let client: SupabaseClient
    init(client: SupabaseClient) { self.client = client }

    func monthlySeason(viewerID: UUID) async throws -> RivalSeason {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let dto: RivalSeasonDTO = try await database.rpc("monthly_rival_season_v1").execute().value
            try Task.checkCancellation()
            guard client.auth.currentUser?.id == viewerID else { throw LiftRankServiceError.sessionExpired }
            return try dto.season(for: viewerID)
        } catch let error as PostgrestError where error.code == "PGRST202" && error.message.contains("monthly_rival_season_v1") {
            throw LiftRankServiceError.configurationMissing
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func verifiedTotalStandings(viewerID: UUID) async throws -> [CompeteStanding] {
        struct Parameters: Encodable {
            let ranking_type = "total"
            let verified_only = true
        }
        struct Row: Decodable {
            let athlete_id: UUID
            let public_display_name: String?
            let handle: String?
            let rank: Int
            let score: Double
            let latest_evidence_available: Bool
        }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            var rows: [Row] = []
            let pageSize = 500
            // The RPC orders by its returned rank and athlete ID.
            while true {
                try Task.checkCancellation()
                let start = rows.count
                let page: [Row] = try await database.rpc("get_public_leaderboard_v3", params: Parameters())
                    .range(from: start, to: start + pageSize - 1).execute().value
                rows += page
                if page.count < pageSize { break }
            }
            return rows.filter { $0.latest_evidence_available && $0.score.isFinite && $0.score > 0 }.map { row in
                let name = row.public_display_name?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .init(id: row.athlete_id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? row.handle ?? "Athlete",
                             rank: row.rank, totalKilograms: RankingCalculator.poundsToKilograms(row.score))
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func entries(filters: LeaderboardFilters, verifiedOnly: Bool) async throws -> [LeaderboardEntry] {
        try await entries(filters: filters, verifiedOnly: verifiedOnly, database: client.schema("public"), viewerID: nil)
    }

    func entries(filters: LeaderboardFilters, verifiedOnly: Bool, viewerID: UUID) async throws -> [LeaderboardEntry] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await entries(filters: filters, verifiedOnly: verifiedOnly, database: database, viewerID: viewerID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func entries(filters: LeaderboardFilters, verifiedOnly: Bool, database: PostgrestClient, viewerID: UUID?) async throws -> [LeaderboardEntry] {
        do {
            let weightClass = filters.weightClassID.flatMap { id in WeightClassCatalog.all.first { $0.id == id } }
            let selfReportedOnly = filters.verificationLevel == .selfReported && !verifiedOnly
            let params = LeaderboardParameters(
                exerciseID: filters.exerciseID,
                rankingType: filters.rankingType.rawValue,
                gymID: filters.gymID,
                city: filters.city,
                region: filters.state,
                country: filters.country,
                ageBand: filters.ageGroup,
                sexCategory: filters.sexCategory?.rawValue,
                weightMinKG: weightClass?.minKilograms,
                weightMaxKG: weightClass?.maxKilograms,
                verifiedOnly: selfReportedOnly ? nil : verifiedOnly,
                timeRange: filters.timeRange,
                repetitionCount: filters.repetitionCount,
                cityIDFilter: filters.cityID,
                experienceLevelFilter: filters.experienceLevel?.rawValue.lowercased(),
                evidenceFilter: filters.verificationLevel.map {
                    $0 == .selfReported ? "self_reported" : "video_backed"
                }
            )

            var entries: [LeaderboardEntry] = []
            let pageSize = 200
            var offset = 0
            while true {
                let rows: [RankedLiftIDDTO] = try await database
                    .rpc(selfReportedOnly ? "get_self_reported_ranked_lift_ids" : "get_ranked_lift_ids", params: params)
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                var breakdowns: [UUID: PowerliftingBreakdown] = [:]
                if !rows.isEmpty && (filters.rankingType == .total || filters.rankingType == .relativeTotal) {
                    let movements = ["back-squat", "barbell-bench-press", "conventional-deadlift", "sumo-deadlift"]
                    let tasks = movements.map { movement in
                        Task {
                            var movementParams = params
                            movementParams.exerciseID = movement
                            movementParams.rankingType = RankingType.absolute.rawValue
                            let result: [RankedLiftIDDTO] = try await database
                                .rpc(selfReportedOnly ? "get_self_reported_ranked_lift_ids" : "get_ranked_lift_ids", params: movementParams)
                                .in("user_id", values: rows.map { $0.userID.uuidString })
                                .execute().value
                            return result
                        }
                    }
                    for (movement, task) in zip(movements, tasks) {
                        for entry in try await task.value {
                            var breakdown = breakdowns[entry.userID] ?? PowerliftingBreakdown(
                                squatKilograms: nil, benchKilograms: nil, deadliftKilograms: nil
                            )
                            switch movement {
                            case "back-squat": breakdown.squatKilograms = entry.score
                            case "barbell-bench-press": breakdown.benchKilograms = entry.score
                            default: breakdown.deadliftKilograms = max(breakdown.deadliftKilograms ?? 0, entry.score)
                            }
                            breakdowns[entry.userID] = breakdown
                        }
                    }
                }
                let submissions = try await SupabaseLiftService(client: client).submissions(ids: rows.map(\.liftID), database: database)
                let lifts = Dictionary(uniqueKeysWithValues: submissions.map { ($0.id, $0) })

                let profileService = SupabaseProfileService(client: client)
                var seenUsers = Set<UUID>()
                let userIDs = rows.filter { lifts[$0.liftID] != nil }.map(\.userID).filter { seenUsers.insert($0).inserted }
                var cardsByUserID: [UUID: PublicProfileCard] = [:]
                for start in stride(from: 0, to: userIDs.count, by: 8) {
                    let batch = Array(userIDs[start..<min(start + 8, userIDs.count)])
                    let tasks = batch.map { userID in
                        Task { try await profileService.profileCard(userID: userID, viewerID: viewerID) }
                    }
                    var firstError: Error?
                    for (userID, task) in zip(batch, tasks) {
                        do {
                            cardsByUserID[userID] = try await task.value
                        } catch {
                            firstError = firstError ?? error
                        }
                    }
                    if let firstError { throw firstError }
                }

                for row in rows {
                    guard let lift = lifts[row.liftID], !lift.hasUnavailableStatus,
                          lift.userID == row.userID, let card = cardsByUserID[row.userID] else { continue }
                    let profile = SupabaseProfileMapper.leaderboard(
                        card: card,
                        bodyweightPounds: lift.bodyweightAtLift,
                        fallbackGymID: lift.gymID,
                        bodyweightVisible: row.bodyweightVisible
                    )
                    entries.append(
                        LeaderboardEntry(
                            rank: row.rank,
                            profile: profile,
                            lift: lift,
                            rankMovement: row.rankMovement,
                            score: row.score,
                            powerliftingBreakdown: breakdowns[row.userID]
                        )
                    )
                }
                guard rows.count == pageSize else { break }
                offset += pageSize
            }
            return entries
        }
        catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }
}
