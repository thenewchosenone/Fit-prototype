import Foundation
import Supabase

final class SupabaseWorkoutSyncService: WorkoutSyncService {
    private let client: SupabaseClient
    private let fetch: PostgrestClient.FetchHandler

    init(
        client: SupabaseClient,
        fetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) {
        self.client = client
        self.fetch = fetch
    }

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let pageSize = 100
            var rows: [WorkoutPlanDocumentDTO] = []
            var lastID: UUID?
            while true {
                var query = database.from("workout_plan_documents").select().eq("owner_id", value: ownerID)
                if let lastID { query = query.gt("id", value: lastID) }
                let page: [WorkoutPlanDocumentDTO] = try await query
                    .order("id")
                    .limit(pageSize)
                    .execute().value
                rows.append(contentsOf: page)
                guard page.count == pageSize else { break }
                lastID = page.last?.id
            }
            return try rows.map { row in
                guard row.ownerID == ownerID, let document = row.document else {
                    throw LiftRankServiceError.server("A saved plan could not be read. Try syncing again.")
                }
                return document
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func publicWorkoutSummaries(for userID: UUID) async throws -> [PublicWorkoutSummary] {
        do {
            let rows: [PublicWorkoutSummaryDTO] = try await client.rpc("get_profile_workout_summaries", params: ["target_user_id": userID])
                .execute().value
            return rows.map(\.summary)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func ownWorkoutShares(workoutIDs: [UUID], ownerID: UUID) async throws -> [UUID: WorkoutShareBaseline] {
        let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
        return try await readOwnWorkoutShares(workoutIDs: Set(workoutIDs), ownerID: ownerID, database: database)
    }

    func setWorkoutSharing(
        audience: WorkoutShareAudience, title: String, detail: String, baseline: WorkoutShareBaseline, ownerID: UUID
    ) async throws -> WorkoutShareBaseline {
        guard baseline.ownerID == ownerID else { throw LiftRankServiceError.sessionExpired }
        if let record = baseline.record {
            guard record.audience != .private, validWorkoutShareText(title: record.title, detail: record.detail),
                  record.removedAt.map({ workoutShareDate($0) != nil }) ?? true else {
                throw WorkoutSharingError.invalidResponse
            }
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard audience == .private || validWorkoutShareText(title: title, detail: detail) else {
            throw LiftRankServiceError.invalidInput("Check the workout audience, title and description.")
        }
        let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
        let parameters = SaveWorkoutShareParameters(workoutID: baseline.workoutID, audience: audience,
                                                    title: title, detail: detail, expected: baseline.record)
        func matches(_ saved: WorkoutShareBaseline) -> Bool {
            guard saved.audience == audience else { return false }
            return audience == .private || (saved.record?.title == title && saved.record?.detail == detail)
        }
        let acknowledgement: Result<WorkoutShareBaseline, Error>
        do {
            let row: WorkoutShareRow? = try await database.rpc("set_own_workout_share", params: parameters)
                .retry(enabled: false).execute().value
            let saved = try row.map { try $0.validated(ownerID: ownerID, workoutIDs: [baseline.workoutID]) }
                ?? WorkoutShareBaseline(ownerID: ownerID, workoutID: baseline.workoutID, record: nil)
            acknowledgement = .success(saved)
        } catch {
            acknowledgement = .failure(error)
        }
        try await assertCurrentWorkoutSharingViewer(ownerID)
        if case .success(let saved) = acknowledgement, matches(saved) { return saved }

        let writeError: Error?
        if case .failure(let error) = acknowledgement { writeError = error }
        else { writeError = nil }
        let conflict = (writeError as? PostgrestError)?.code == "40001"

        // Confirm the state with one read. Retrying the write could overwrite a newer choice.
        let verified: [UUID: WorkoutShareBaseline]
        do {
            verified = try await readOwnWorkoutShares(workoutIDs: [baseline.workoutID], ownerID: ownerID, database: database)
        } catch {
            if error is CancellationError || (error as? LiftRankServiceError) == .sessionExpired { throw error }
            throw conflict ? WorkoutSharingError.conflict : WorkoutSharingError.confirmationUnavailable
        }
        if let saved = verified[baseline.workoutID], matches(saved) { return saved }
        if conflict { throw WorkoutSharingError.conflict }
        if let rejected = writeError as? PostgrestError, rejected.code != nil {
            throw SupabaseServiceErrorMapper.map(rejected)
        }
        throw WorkoutSharingError.confirmationUnavailable
    }

    func profileSharedWorkouts(
        ownerID: UUID, viewerID: UUID, before: SharedWorkoutCursor?, limit: Int, workoutID: UUID?, publicPreview: Bool
    ) async throws -> SharedWorkoutPage {
        guard (1...50).contains(limit),
              before.map({ $0.ownerID == ownerID && $0.viewerID == viewerID && $0.publicPreview == publicPreview &&
                  workoutShareDate($0.completedAt) != nil }) ?? true else {
            throw LiftRankServiceError.invalidInput("This shared workout page is invalid.")
        }
        let database = try await workoutSharingReadClient(viewerID: viewerID, publicPreview: publicPreview)
        let parameters = ReadSharedWorkoutsParameters(ownerID: ownerID, before: before, limit: limit, workoutID: workoutID)
        let rows: [SharedWorkoutRow] = try await readWorkoutSharing(
            "get_profile_shared_workouts", parameters: parameters, viewerID: viewerID, database: database
        )
        guard rows.count <= (workoutID == nil ? limit : 1),
              Set(rows.map(\.workoutID)).count == rows.count,
              Set(rows.map(\.shareID)).count == rows.count,
              !rows.contains(where: { $0.workoutID == before?.workoutID }),
              !publicPreview || rows.allSatisfy({ $0.audience == .public }) else {
            throw WorkoutSharingError.invalidResponse
        }
        let workouts = try rows.map { try $0.validated(ownerID: ownerID, workoutID: workoutID) }
        let nextCursor = workoutID == nil && rows.count == limit ? rows.last.map {
            SharedWorkoutCursor(ownerID: ownerID, viewerID: viewerID, publicPreview: publicPreview,
                               completedAt: $0.completedAt, workoutID: $0.workoutID)
        } : nil
        return SharedWorkoutPage(workouts: workouts, nextCursor: nextCursor)
    }

    func profileCompletedLifts(
        ownerID: UUID, viewerID: UUID, before: CompletedLiftCursor?, publicPreview: Bool
    ) async throws -> CompletedLiftPage {
        guard before.map({ $0.ownerID == ownerID && $0.viewerID == viewerID && $0.publicPreview == publicPreview &&
            workoutShareDate($0.completedAt) != nil }) ?? true else {
            throw LiftRankServiceError.invalidInput("This completed lifts page is invalid.")
        }
        let database = try await workoutSharingReadClient(viewerID: viewerID, publicPreview: publicPreview)
        return try await readCompletedLifts(ownerID: ownerID, viewerID: viewerID, before: before,
                                           publicPreview: publicPreview, database: database)
    }

    func setCompletedLiftPrivacy(_ isPrivate: Bool, baseline: CompletedLiftRecord, ownerID: UUID) async throws -> Bool {
        guard baseline.ownerID == ownerID, baseline.canEditPrivacy else { throw LiftRankServiceError.permissionDenied }
        let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
        let parameters = SetCompletedLiftPrivacyParameters(workoutID: baseline.workoutID, setID: baseline.setID,
                                                           isPrivate: isPrivate, expected: baseline.isPrivate)
        let acknowledgement: Result<Bool, Error>
        do {
            let saved: Bool = try await database.rpc("set_own_completed_lift_privacy", params: parameters)
                .retry(enabled: false).execute().value
            acknowledgement = .success(saved)
        } catch {
            acknowledgement = .failure(error)
        }
        try await assertCurrentWorkoutSharingViewer(ownerID)
        if case .success(let saved) = acknowledgement, saved == isPrivate { return saved }
        let writeError: Error?
        if case .failure(let error) = acknowledgement { writeError = error }
        else { writeError = nil }

        do {
            var before = baseline.pageBefore
            var seenCursors: Set<String> = []
            while true {
                let page = try await readCompletedLifts(ownerID: ownerID, viewerID: ownerID, before: before,
                                                        publicPreview: false, database: database)
                if let saved = page.records.first(where: { $0.id == baseline.id }) {
                    if saved.isPrivate == isPrivate { return isPrivate }
                    break
                }
                guard let next = page.nextCursor,
                      page.records.last.map({ $0.completedAt >= baseline.completedAt }) == true,
                      seenCursors.insert("\(next.workoutID):\(next.setID)").inserted else { break }
                before = next
            }
        } catch {
            throw workoutSharingConfirmationError(writeError: writeError, readError: error)
        }
        throw workoutSharingConfirmationError(writeError: writeError)
    }

    func setPublishCompletedLifts(_ enabled: Bool, baseline: CompletedLiftPage, ownerID: UUID) async throws -> Bool {
        guard baseline.ownerID == ownerID, baseline.canEditPrivacy else { throw LiftRankServiceError.permissionDenied }
        let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
        let parameters = ["changes": ["publish_completed_lifts": String(enabled)],
                          "expected": ["publish_completed_lifts": String(baseline.publicByDefault)]]
        let writeError: Error?
        do {
            try await database.rpc("save_own_settings", params: parameters).retry(enabled: false).execute()
            writeError = nil
        } catch {
            writeError = error
        }
        try await assertCurrentWorkoutSharingViewer(ownerID)
        do {
            let page = try await readCompletedLifts(ownerID: ownerID, viewerID: ownerID, before: nil,
                                                    publicPreview: false, database: database)
            if page.publicByDefault == enabled { return enabled }
        } catch {
            throw workoutSharingConfirmationError(writeError: writeError, readError: error)
        }
        throw workoutSharingConfirmationError(writeError: writeError)
    }

    private func readCompletedLifts(
        ownerID: UUID, viewerID: UUID, before: CompletedLiftCursor?, publicPreview: Bool, database: PostgrestClient
    ) async throws -> CompletedLiftPage {
        let parameters = ReadCompletedLiftsParameters(ownerID: ownerID, before: before)
        let response: CompletedLiftsResponse = try await readWorkoutSharing(
            "get_profile_completed_lifts", parameters: parameters, viewerID: viewerID, database: database
        )
        let canEdit = !publicPreview && ownerID == viewerID
        guard response.records.count <= 50,
              canEdit || response.publicByDefault || response.records.isEmpty else {
            throw WorkoutSharingError.invalidResponse
        }
        let records = try response.records.map { try $0.validated(ownerID: ownerID, canEdit: canEdit, before: before) }
        guard Set(records.map(\.id)).count == records.count,
              !records.contains(where: { $0.workoutID == before?.workoutID && $0.setID == before?.setID }) else {
            throw WorkoutSharingError.invalidResponse
        }
        let nextCursor = response.records.count == 50 ? response.records.last.map {
            CompletedLiftCursor(ownerID: ownerID, viewerID: viewerID, publicPreview: publicPreview,
                                completedAt: $0.completedAt, workoutID: $0.workoutID, setID: $0.setID)
        } : nil
        return CompletedLiftPage(ownerID: ownerID, canEditPrivacy: canEdit, records: records,
                                 publicByDefault: response.publicByDefault, nextCursor: nextCursor)
    }

    private func workoutSharingReadClient(viewerID: UUID, publicPreview: Bool) async throws -> PostgrestClient {
        guard publicPreview else { return try await client.ownerBoundDatabase(ownerID: viewerID, fetch: fetch) }
        try await assertCurrentWorkoutSharingViewer(viewerID)
        var configuration = client.schema("public").configuration
        configuration.fetch = fetch
        guard let publicKey = client.headers.first(where: {
            $0.key.caseInsensitiveCompare("apikey") == .orderedSame
        })?.value else {
            throw LiftRankServiceError.configurationMissing
        }
        configuration.headers = configuration.headers.filter {
            $0.key.caseInsensitiveCompare("authorization") != .orderedSame
        }
        return PostgrestClient(configuration: configuration).setAuth(publicKey)
    }

    private func assertCurrentWorkoutSharingViewer(_ viewerID: UUID) async throws {
        try Task.checkCancellation()
        let session: Session
        do { session = try await client.auth.session }
        catch { throw SupabaseServiceErrorMapper.map(error) }
        try Task.checkCancellation()
        guard session.user.id == viewerID else { throw LiftRankServiceError.sessionExpired }
    }

    private func readOwnWorkoutShares(
        workoutIDs: Set<UUID>, ownerID: UUID, database: PostgrestClient
    ) async throws -> [UUID: WorkoutShareBaseline] {
        let ids = workoutIDs.sorted { $0.uuidString < $1.uuidString }
        var records: [UUID: WorkoutShareBaseline] = [:]
        var seenShareIDs: Set<UUID> = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            let rows: [WorkoutShareRow] = try await readWorkoutSharing(
                "get_own_workout_share_states", parameters: ["workout_ids": batch],
                viewerID: ownerID, database: database
            )
            guard rows.count <= batch.count else { throw WorkoutSharingError.invalidResponse }
            let batchIDs = Set(batch)
            for row in rows {
                let baseline = try row.validated(ownerID: ownerID, workoutIDs: batchIDs)
                guard records[row.workoutID] == nil, seenShareIDs.insert(row.id).inserted else {
                    throw WorkoutSharingError.invalidResponse
                }
                records[row.workoutID] = baseline
            }
            for id in batch where records[id] == nil {
                records[id] = WorkoutShareBaseline(ownerID: ownerID, workoutID: id, record: nil)
            }
        }
        return records
    }

    private func readWorkoutSharing<Parameters: Encodable, Response: Decodable>(
        _ rpc: String, parameters: Parameters, viewerID: UUID, database: PostgrestClient
    ) async throws -> Response {
        try await assertCurrentWorkoutSharingViewer(viewerID)
        let response: Response
        do { response = try await database.rpc(rpc, params: parameters).execute().value }
        catch is DecodingError { throw WorkoutSharingError.invalidResponse }
        catch let error as WorkoutSharingError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
        try await assertCurrentWorkoutSharingViewer(viewerID)
        return response
    }

    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        guard !document.isSeededDemoData else { throw LiftRankServiceError.invalidInput("Demo data cannot be synced.") }
        do {
            let userID = document.ownerID
            let database = try await client.ownerBoundDatabase(ownerID: userID, fetch: fetch)
            let next = WorkoutPlanDocumentDTO(document: document, revision: max(1, expectedRevision + 1))
            if expectedRevision == 0 {
                do {
                    let saved: WorkoutPlanDocumentDTO = try await database.from("workout_plan_documents").insert(next).select().single().execute().value
                    guard let value = saved.document else { throw LiftRankServiceError.server("The saved plan could not be read.") }
                    return .saved(value)
                } catch let error as PostgrestError where error.code == "23505" {
                    return try await preserveConflict(document, expectedRevision: expectedRevision, database: database)
                }
            }

            let updated: [WorkoutPlanDocumentDTO] = try await database
                .from("workout_plan_documents")
                .update(next)
                .eq("owner_id", value: userID)
                .eq("id", value: document.id)
                .eq("revision", value: expectedRevision)
                .select()
                .execute()
                .value
            guard let saved = updated.first?.document else {
                return try await preserveConflict(document, expectedRevision: expectedRevision, database: database)
            }
            return .saved(saved)
        } catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            return try await database.rpc("delete_own_workout_plan", params: ["target_plan_id": id]).execute().value
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> {
        try await deletionIDs(ownerID: ownerID, table: "workout_plan_deletions", idColumn: "plan_id")
    }

    func deleteDuplicatePlan(_ document: WorkoutPlanDocument) async throws -> Bool {
        do {
            let userID = document.ownerID
            let database = try await client.ownerBoundDatabase(ownerID: userID, fetch: fetch)
            let payload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: document.payload)
            guard !payload.plan.isActive,
                  payload.plan.name.hasSuffix(" (Conflict copy)") else {
                throw LiftRankServiceError.invalidInput("Only an inactive conflict copy can be cleaned up.")
            }
            let deleted: [WorkoutPlanDocumentDTO] = try await database.from("workout_plan_documents")
                .delete().eq("owner_id", value: userID).eq("id", value: document.id)
                .eq("revision", value: document.revision).select().execute().value
            return !deleted.isEmpty
        } catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let pageSize = 200
            var rows: [CompletedWorkoutSnapshotDTO] = []
            var offset = 0
            while true {
                var query = database.from("completed_workout_snapshots").select().eq("owner_id", value: ownerID)
                if let since { query = query.gt("completed_at", value: since) }
                let page: [CompletedWorkoutSnapshotDTO] = try await query
                    .order("completed_at", ascending: true)
                    .order("id")
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute().value
                rows.append(contentsOf: page)
                guard page.count == pageSize else { break }
                offset += pageSize
            }
            return try rows.map { row in
                guard row.ownerID == ownerID, let snapshot = row.snapshot else {
                    throw LiftRankServiceError.server("A saved workout could not be read. Try syncing again.")
                }
                return snapshot
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> {
        try await deletionIDs(ownerID: ownerID, table: "completed_workout_deletions", idColumn: "workout_id")
    }

    private func deletionIDs(ownerID: UUID, table: String, idColumn: String) async throws -> Set<UUID> {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let pageSize = 200
            var result: Set<UUID> = []
            var cursor: UUID?
            while true {
                var query = database.from(table).select("id:\(idColumn)").eq("owner_id", value: ownerID)
                if let cursor { query = query.gt(idColumn, value: cursor) }
                let rows: [DeletionDTO] = try await query.order(idColumn).limit(pageSize).execute().value
                result.formUnion(rows.map(\.id))
                guard rows.count == pageSize else { return result }
                cursor = rows.last?.id
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {
        guard !snapshot.isSeededDemoData else { return }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: snapshot.ownerID, fetch: fetch)
            let row = CompletedWorkoutSnapshotDTO(snapshot: snapshot)
            try await database.from("completed_workout_snapshots").upsert(row, onConflict: "owner_id,id").execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            try await database.from("completed_workout_snapshots")
                .delete()
                .eq("owner_id", value: ownerID)
                .eq("id", value: id)
                .execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func preserveConflict(_ document: WorkoutPlanDocument, expectedRevision: Int, database: PostgrestClient) async throws -> WorkoutSyncResult {
        let ownerID = document.ownerID
        let serverRow: WorkoutPlanDocumentDTO = try await database.from("workout_plan_documents")
            .select().eq("owner_id", value: ownerID).eq("id", value: document.id).single().execute().value
        guard let server = serverRow.document else { throw LiftRankServiceError.server("The server plan could not be read.") }
        let payload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: document.payload)
        let serverPayload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: server.payload)
        if payload.canonicalized == serverPayload.canonicalized { return .saved(server) }
        let localCopy = try document.conflictCopy(expectedRevision: expectedRevision)
        let copyRow = WorkoutPlanDocumentDTO(document: localCopy, revision: 1)
        let inserted: WorkoutPlanDocumentDTO
        do {
            inserted = try await database.from("workout_plan_documents").insert(copyRow).select().single().execute().value
        } catch let error as PostgrestError where error.code == "23505" {
            inserted = try await database.from("workout_plan_documents").select()
                .eq("owner_id", value: ownerID).eq("id", value: localCopy.id).single().execute().value
        }
        guard let savedCopy = inserted.document else { throw LiftRankServiceError.server("The conflict copy could not be read.") }
        return .conflict(server: server, localCopy: savedCopy)
    }
}

private func workoutSharingConfirmationError(writeError: Error?, readError: Error? = nil) -> Error {
    if let readError, readError is CancellationError || (readError as? LiftRankServiceError) == .sessionExpired {
        return readError
    }
    if let rejected = writeError as? PostgrestError, let code = rejected.code {
        if code == "40001" { return WorkoutSharingError.conflict }
        return SupabaseServiceErrorMapper.map(rejected)
    }
    return WorkoutSharingError.confirmationUnavailable
}

private func validWorkoutShareText(title: String, detail: String) -> Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        title.utf16.count <= 120 && detail.utf16.count <= 1_000
}

private func workoutShareDate(_ value: String) -> Date? {
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = format.date(from: value) { return date }
    format.formatOptions = [.withInternetDateTime]
    return format.date(from: value)
}

private struct WorkoutShareRow: Decodable {
    let id: UUID
    let ownerID: UUID
    let workoutID: UUID
    let audience: WorkoutShareAudience
    let title: String
    let detail: String
    let removedAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, audience, title, detail
        case ownerID = "owner_id"
        case workoutID = "workout_id"
        case removedAt = "removed_at"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        ownerID = try fields.decode(UUID.self, forKey: .ownerID)
        workoutID = try fields.decode(UUID.self, forKey: .workoutID)
        audience = try fields.decode(WorkoutShareAudience.self, forKey: .audience)
        title = try fields.decode(String.self, forKey: .title)
        detail = try fields.decode(String.self, forKey: .detail)
        removedAt = try fields.decode(String?.self, forKey: .removedAt)
    }

    func validated(ownerID: UUID, workoutIDs: Set<UUID>) throws -> WorkoutShareBaseline {
        guard self.ownerID == ownerID, workoutIDs.contains(workoutID), audience != .private,
              validWorkoutShareText(title: title, detail: detail),
              removedAt.map({ workoutShareDate($0) != nil }) ?? true else {
            throw WorkoutSharingError.invalidResponse
        }
        return WorkoutShareBaseline(ownerID: ownerID, workoutID: workoutID, record: .init(
            id: id, audience: audience, title: title, detail: detail, removedAt: removedAt
        ))
    }
}

private struct SaveWorkoutShareParameters: Encodable {
    let workoutID: UUID
    let audience: WorkoutShareAudience
    let title: String
    let detail: String
    let expected: WorkoutShareBaseline.Record?

    private enum CodingKeys: String, CodingKey {
        case workoutID = "target_workout_id"
        case audience = "new_audience"
        case title = "share_title"
        case detail = "share_detail"
        case expected
    }

    private enum ExpectedKeys: String, CodingKey {
        case id, audience, title, detail
        case removedAt = "removed_at"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(workoutID, forKey: .workoutID)
        try fields.encode(audience, forKey: .audience)
        try fields.encode(title, forKey: .title)
        try fields.encode(detail, forKey: .detail)
        if let expected {
            var previous = fields.nestedContainer(keyedBy: ExpectedKeys.self, forKey: .expected)
            try previous.encode(expected.id.uuidString.lowercased(), forKey: .id)
            try previous.encode(expected.audience, forKey: .audience)
            try previous.encode(expected.title, forKey: .title)
            try previous.encode(expected.detail, forKey: .detail)
            try previous.encode(expected.removedAt, forKey: .removedAt)
        } else {
            try fields.encodeNil(forKey: .expected)
        }
    }
}

private struct ReadSharedWorkoutsParameters: Encodable {
    let ownerID: UUID
    let before: SharedWorkoutCursor?
    let limit: Int
    let workoutID: UUID?

    private enum CodingKeys: String, CodingKey {
        case ownerID = "target_user_id"
        case beforeCompletedAt = "before_completed_at"
        case beforeWorkoutID = "before_workout_id"
        case limit = "result_limit"
        case workoutID = "target_workout_id"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(ownerID, forKey: .ownerID)
        try fields.encode(before?.completedAt, forKey: .beforeCompletedAt)
        try fields.encode(before?.workoutID, forKey: .beforeWorkoutID)
        try fields.encode(limit, forKey: .limit)
        try fields.encode(workoutID, forKey: .workoutID)
    }
}

private struct SharedWorkoutRow: Decodable {
    struct Payload: Decodable {
        let id: UUID
        let unit: UnitSystem
        let duration: Double
        let exercises: [SharedWorkout.Exercise]
        let sets: [SharedWorkout.SetRecord]
    }

    let shareID: UUID
    let workoutID: UUID
    let ownerID: UUID
    let audience: WorkoutShareAudience
    let title: String
    let detail: String
    let completedAt: String
    let payload: Payload

    private enum CodingKeys: String, CodingKey {
        case shareID = "share_id"
        case workoutID = "workout_id"
        case ownerID = "owner_id"
        case completedAt = "completed_at"
        case audience, title, detail, payload
    }

    func validated(ownerID: UUID, workoutID requestedWorkoutID: UUID?) throws -> SharedWorkout {
        let exerciseIDs = Set(payload.exercises.map(\.id))
        guard self.ownerID == ownerID, requestedWorkoutID.map({ workoutID == $0 }) ?? true,
              audience != .private, payload.id == workoutID,
              let date = workoutShareDate(completedAt),
              validWorkoutShareText(title: title, detail: detail),
              payload.duration.isFinite, payload.duration >= 0,
              exerciseIDs.count == payload.exercises.count,
              Set(payload.sets.map(\.id)).count == payload.sets.count,
              payload.sets.allSatisfy({ set in
                  exerciseIDs.contains(set.prescriptionID) && set.setNumber > 0 && set.reps >= 0 &&
                      (set.weight.map({ $0.isFinite && $0 >= 0 }) ?? true) &&
                      (set.rpe.map({ $0.isFinite && (0...10).contains($0) }) ?? true)
              }) else { throw WorkoutSharingError.invalidResponse }
        return SharedWorkout(id: workoutID, ownerID: ownerID, shareID: shareID, title: title, detail: detail,
                             audience: audience, completedAt: date, duration: payload.duration, unit: payload.unit,
                             exercises: payload.exercises, sets: payload.sets)
    }
}

private struct ReadCompletedLiftsParameters: Encodable {
    let ownerID: UUID
    let before: CompletedLiftCursor?

    private enum CodingKeys: String, CodingKey {
        case ownerID = "target_user_id"
        case beforeCompletedAt = "before_completed_at"
        case beforeWorkoutID = "before_workout_id"
        case beforeSetID = "before_set_id"
        case limit = "result_limit"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(ownerID, forKey: .ownerID)
        try fields.encode(before?.completedAt, forKey: .beforeCompletedAt)
        try fields.encode(before?.workoutID, forKey: .beforeWorkoutID)
        try fields.encode(before?.setID, forKey: .beforeSetID)
        try fields.encode(50, forKey: .limit)
    }
}

private struct SetCompletedLiftPrivacyParameters: Encodable {
    let workoutID: UUID
    let setID: UUID
    let isPrivate: Bool
    let expected: Bool

    private enum CodingKeys: String, CodingKey {
        case workoutID = "target_workout_id"
        case setID = "target_set_id"
        case isPrivate = "new_private"
        case expected = "expected_private"
    }
}

private struct CompletedLiftsResponse: Decodable {
    let publicByDefault: Bool
    let records: [CompletedLiftRow]

    private enum CodingKeys: String, CodingKey {
        case publicByDefault = "public_by_default"
        case records
    }
}

private struct CompletedLiftRow: Decodable {
    let workoutID: UUID
    let setID: UUID
    let completedAt: String
    let exerciseName: String
    let trackingType: String
    let setNumber: Int
    let weightKilograms: Double?
    let reps: Int?
    let seconds: Int?
    let isWarmup: Bool
    let isPrivate: Bool

    private enum CodingKeys: String, CodingKey {
        case workoutID = "workout_id"
        case setID = "set_id"
        case completedAt = "completed_at"
        case exerciseName = "exercise_name"
        case trackingType = "tracking_type"
        case setNumber = "set_number"
        case weightKilograms = "weight_kg"
        case reps, seconds
        case isWarmup = "is_warmup"
        case isPrivate = "is_private"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        workoutID = try fields.decode(UUID.self, forKey: .workoutID)
        setID = try fields.decode(UUID.self, forKey: .setID)
        completedAt = try fields.decode(String.self, forKey: .completedAt)
        exerciseName = try fields.decode(String.self, forKey: .exerciseName)
        trackingType = try fields.decode(String.self, forKey: .trackingType)
        setNumber = try fields.decode(Int.self, forKey: .setNumber)
        weightKilograms = try fields.decode(Double?.self, forKey: .weightKilograms)
        reps = try fields.decode(Int?.self, forKey: .reps)
        seconds = try fields.decode(Int?.self, forKey: .seconds)
        isWarmup = try fields.decode(Bool.self, forKey: .isWarmup)
        isPrivate = try fields.decode(Bool.self, forKey: .isPrivate)
    }

    func validated(ownerID: UUID, canEdit: Bool, before: CompletedLiftCursor?) throws -> CompletedLiftRecord {
        guard let date = workoutShareDate(completedAt), setNumber > 0, canEdit || !isPrivate,
              (reps == nil) != (seconds == nil), (reps ?? seconds ?? -1) >= 0,
              weightKilograms.map({ $0.isFinite && $0 >= 0 }) ?? true else {
            throw WorkoutSharingError.invalidResponse
        }
        return CompletedLiftRecord(ownerID: ownerID, workoutID: workoutID, setID: setID, completedAt: date,
                                   exerciseName: exerciseName, trackingType: trackingType, setNumber: setNumber,
                                   weightKilograms: weightKilograms, reps: reps, seconds: seconds, isWarmup: isWarmup,
                                   isPrivate: isPrivate, canEditPrivacy: canEdit, pageBefore: before)
    }
}

private struct WorkoutPlanDocumentDTO: Codable {
    let id: UUID
    let ownerID: UUID
    let revision: Int
    let name: String
    let payload: String
    let conflictOfRevision: Int?
    let isConflictCopy: Bool
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, revision, name, payload
        case ownerID = "owner_id"
        case conflictOfRevision = "conflict_of_revision"
        case isConflictCopy = "is_conflict_copy"
        case updatedAt = "updated_at"
    }

    init(document: WorkoutPlanDocument, revision: Int) {
        id = document.id; ownerID = document.ownerID; self.revision = revision; name = document.name
        payload = document.payload.base64EncodedString(); conflictOfRevision = document.conflictOfRevision
        isConflictCopy = document.isConflictCopy; updatedAt = document.updatedAt
    }

    var document: WorkoutPlanDocument? {
        guard let data = Data(base64Encoded: payload) else { return nil }
        return WorkoutPlanDocument(id: id, ownerID: ownerID, revision: revision, name: name, payload: data, updatedAt: updatedAt, conflictOfRevision: conflictOfRevision, isConflictCopy: isConflictCopy)
    }
}

private struct DeletionDTO: Decodable {
    let id: UUID
}

private struct PublicWorkoutSummaryDTO: Decodable {
    let id: UUID
    let name: String
    let completedAt: Date
    let duration: Double
    let setCount: Int
    let exerciseNames: [String]

    enum CodingKeys: String, CodingKey {
        case id, name, duration
        case completedAt = "completed_at"
        case setCount = "set_count"
        case exerciseNames = "exercise_names"
    }

    var summary: PublicWorkoutSummary {
        PublicWorkoutSummary(id: id, name: name, completedAt: completedAt, duration: duration,
                             setCount: setCount, exerciseNames: exerciseNames)
    }
}

private struct CompletedWorkoutSnapshotDTO: Codable {
    let id: UUID
    let ownerID: UUID
    let payload: String
    let completedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, payload
        case ownerID = "owner_id"
        case completedAt = "completed_at"
    }

    init(snapshot: CompletedWorkoutSnapshot) {
        id = snapshot.id; ownerID = snapshot.ownerID; payload = snapshot.payload.base64EncodedString(); completedAt = snapshot.completedAt
    }

    var snapshot: CompletedWorkoutSnapshot? {
        guard let data = Data(base64Encoded: payload) else { return nil }
        return CompletedWorkoutSnapshot(id: id, ownerID: ownerID, payload: data, completedAt: completedAt)
    }
}
