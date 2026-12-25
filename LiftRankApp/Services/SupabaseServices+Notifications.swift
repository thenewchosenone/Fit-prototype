import Foundation
import Supabase

@MainActor
final class SupabaseNotificationService: NotificationService {
    private let client: SupabaseClient
    private let fetch: PostgrestClient.FetchHandler

    init(
        client: SupabaseClient,
        fetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) {
        self.client = client
        self.fetch = fetch
    }

    func notifications(ownerID: UUID) async throws -> [NotificationItem] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let rows: [NotificationDTO] = try await database.from("notifications").select()
                .eq("user_id", value: ownerID).order("created_at", ascending: false).limit(100).execute().value
            guard rows.allSatisfy({ $0.userID == ownerID }) else { throw LiftRankServiceError.permissionDenied }
            return rows.map(\.notification)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func markRead(notificationID: UUID, ownerID: UUID) async throws {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let readAt = Date.now.ISO8601Format(.init(includingFractionalSeconds: true))
            let updated: [NotificationReadDTO] = try await database.from("notifications")
                .update(["read_at": readAt]).eq("id", value: notificationID).eq("user_id", value: ownerID)
                .is("read_at", value: nil).select("id,user_id,read_at").execute().value
            if !updated.isEmpty {
                guard updated.count == 1, updated.first?.acknowledges(id: notificationID, ownerID: ownerID) == true else {
                    throw LiftRankServiceError.permissionDenied
                }
                return
            }

            // A retry after an acknowledged (or lost-response) write keeps the existing timestamp.
            let existing: [NotificationReadDTO] = try await database.from("notifications")
                .select("id,user_id,read_at").eq("id", value: notificationID).eq("user_id", value: ownerID)
                .limit(1).execute().value
            guard existing.count == 1, existing.first?.acknowledges(id: notificationID, ownerID: ownerID) == true else {
                throw LiftRankServiceError.server("This notification is no longer available.")
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func registerDevice(_ registration: PushDeviceRegistration) async throws {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: registration.userID, fetch: fetch)
            try await database.rpc("register_device_token", params: DeviceTokenParameters(registration: registration)).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func revokeDevice(deviceID: String, ownerID: UUID) async throws {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            try await database.rpc("revoke_device_token", params: ["target_device_id": deviceID]).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }
}

private struct NotificationReadDTO: Decodable {
    let id: UUID
    let userID: UUID
    let readAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case readAt = "read_at"
    }

    func acknowledges(id: UUID, ownerID: UUID) -> Bool {
        self.id == id && userID == ownerID && readAt != nil
    }
}

private struct NotificationDTO: Decodable {
    let id: UUID
    let userID: UUID
    let title: String
    let body: String
    let kind: String
    let destination: NotificationDestination
    let readAt: Date?
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, title, body, kind, destination
        case userID = "user_id"
        case readAt = "read_at"
        case createdAt = "created_at"
    }

    var notification: NotificationItem {
        .init(id: id, title: title, message: body, kind: kind, createdAt: createdAt, isRead: readAt != nil, destination: destination)
    }
}
private struct DeviceTokenParameters:Encodable{let id:UUID;let deviceID:String;let token:String;let environment:String;enum CodingKeys:String,CodingKey{case id,token,environment;case deviceID="target_device_id"};init(registration:PushDeviceRegistration){id=registration.id;deviceID=registration.deviceID;token=registration.token;environment=registration.environment}}
