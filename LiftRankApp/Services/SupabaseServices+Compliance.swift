import Foundation
import Supabase

private struct LegalAcceptanceDTO: Codable {
    let id: UUID
    let userID: UUID
    let documentKind: String
    let documentVersion: String
    let acceptedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case documentKind = "document_kind"
        case documentVersion = "document_version"
        case acceptedAt = "accepted_at"
    }
}

private struct LegalAcceptanceInsertDTO: Encodable {
    let userID: UUID
    let documentKind: String
    let documentVersion: String

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case documentKind = "document_kind"
        case documentVersion = "document_version"
    }
}

@MainActor
final class SupabaseLegalAcceptanceService: LegalAcceptanceService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func acceptances() async throws -> [LegalAcceptanceRecord] {
        do {
            let rows: [LegalAcceptanceDTO] = try await client
                .from("legal_acceptances")
                .select()
                .execute()
                .value

            return rows.map {
                LegalAcceptanceRecord(
                    id: $0.id,
                    userID: $0.userID,
                    documentKind: $0.documentKind,
                    documentVersion: $0.documentVersion,
                    acceptedAt: $0.acceptedAt
                )
            }
        } catch {
            throw SupabaseServiceErrorMapper.map(error)
        }
    }

    func accept(documents: [LegalDocument]) async throws {
        guard !documents.isEmpty else { return }

        do {
            let userID = try await client.auth.session.user.id
            let accepted = try await acceptances()
            let acceptedKeys = Set(accepted.map { "\($0.documentKind):\($0.documentVersion)" })
            let rows = documents
                .filter { !acceptedKeys.contains("\($0.kind.rawValue):\($0.version)") }
                .map {
                    LegalAcceptanceInsertDTO(
                        userID: userID,
                        documentKind: $0.kind.rawValue,
                        documentVersion: $0.version
                    )
                }

            guard !rows.isEmpty else { return }

            try await client
                .from("legal_acceptances")
                .insert(rows)
                .execute()
        } catch {
            throw SupabaseServiceErrorMapper.map(error)
        }
    }
}

struct SupabaseAccountDeletionService: AccountDeletionService {
    let client: SupabaseClient
    let serverURL: URL
    var fetch: FunctionsClient.FetchHandler = { try await URLSession.shared.data(for: $0) }

    func deleteAccount(ownerID: UUID, appleAuthorizationCode: String?) async throws {
        let session: Session
        do { session = try await client.auth.session }
        catch { throw SupabaseServiceErrorMapper.map(error) }
        guard session.user.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        try Task.checkCancellation()

        // The shared Functions transport replaces Authorization with the active session.
        let functions = FunctionsClient(
            url: serverURL.appendingPathComponent("functions/v1"),
            headers: client.headers,
            fetch: fetch
        )
        functions.setAuth(token: session.accessToken)
        let unconfirmed = LiftRankServiceError.server(
            "We couldn’t confirm that your account was deleted. Try again or contact support."
        )
        do {
            let status = try await functions.invoke(
                "delete-account",
                options: FunctionInvokeOptions(body: appleAuthorizationCode.map { ["appleAuthorizationCode": $0] } ?? [:])
            ) { _, response in response.statusCode }
            guard status == 204 else { throw unconfirmed }
        } catch FunctionsError.httpError(code: 503, let data)
            where supabaseStructuredErrorCode(in: data) == "account_deletion_deferred" {
            throw LiftRankServiceError.server("Your account was not deleted. Try again later or contact support.")
        } catch {
            // A dropped response is ambiguous. Only explicit Auth user absence confirms deletion.
            guard await confirmsUserAbsence(token: session.accessToken) else { throw unconfirmed }
        }
    }

    private func confirmsUserAbsence(token: String) async -> Bool {
        guard let (data, response) = try? await client.authUserResponse(serverURL: serverURL, accessToken: token, fetch: fetch),
              let response = response as? HTTPURLResponse,
              (400..<500).contains(response.statusCode) else { return false }
        return supabaseStructuredErrorCode(in: data) == "user_not_found"
    }
}
