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
