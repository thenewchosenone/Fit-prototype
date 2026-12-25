import Foundation
import Supabase

extension SupabaseClient {
    func authUserResponse(
        serverURL: URL,
        accessToken: String,
        fetch: @escaping FunctionsClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) async throws -> (Data, URLResponse) {
        // The SDK clears its active session on some lookup failures even with an explicit JWT.
        var request = URLRequest(
            url: serverURL.appendingPathComponent("auth/v1/user"),
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = headers
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("2024-01-01", forHTTPHeaderField: "X-Supabase-Api-Version")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        return try await fetch(request)
    }

    func ownerBoundDatabase(
        ownerID: UUID,
        fetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) async throws -> PostgrestClient {
        let session = try await auth.session
        guard session.user.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        try Task.checkCancellation()
        var configuration = schema("public").configuration
        // The shared client's fetch updates Authorization from the active auth session.
        // Keep the validated session attached to every request in this operation.
        configuration.fetch = fetch
        let database = PostgrestClient(configuration: configuration)
        database.setAuth(session.accessToken)
        return database
    }
}

func supabaseStructuredErrorCode(in data: Data) -> String? {
    (try? JSONDecoder().decode(SupabaseErrorCode.self, from: data))?.value
}

private struct SupabaseErrorCode: Decodable {
    let value: String?

    enum CodingKeys: String, CodingKey {
        case code
        case legacyCode = "error_code"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try fields.decodeIfPresent(String.self, forKey: .legacyCode)
        let current: String?
        if (try? fields.decode(Int.self, forKey: .code)) != nil {
            current = nil
        } else {
            current = try fields.decodeIfPresent(String.self, forKey: .code)
        }
        if let current, let legacy, current != legacy {
            value = nil
        } else {
            value = current ?? legacy
        }
    }
}

// Core service surface is now split by domain in:
// - SupabaseServices+Competition.swift
// - SupabaseServices+Leaderboard.swift
// - SupabaseServices+Accounts.swift
// - SupabaseServices+Notifications.swift
// - SupabaseServices+Social.swift
// - SupabaseServices+Verification.swift
// - SupabaseServices+MediaUpload.swift
// - SupabaseServices+WorkoutSync.swift
// - SupabaseServices+Analytics.swift
// - SupabaseServices+Compliance.swift
