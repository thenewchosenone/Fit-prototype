import Foundation
import Supabase

@MainActor
final class SupabaseAuthenticationService: AuthenticationService {
    let client: SupabaseClient
    private let serverURL: URL
    private let fetch: FunctionsClient.FetchHandler
    var isConfigured: Bool { true }
    var isDemoMode: Bool { false }

    init(
        client: SupabaseClient,
        serverURL: URL,
        fetch: @escaping FunctionsClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) {
        self.client = client
        self.serverURL = serverURL
        self.fetch = fetch
    }

    func restoreSession() async throws -> AccountSession? {
        let session: Session
        do {
            session = try await client.auth.session
        } catch let error as AuthError where error == .sessionMissing || error.errorCode == .userNotFound
            || error.errorCode == .sessionNotFound {
            guard client.auth.currentSession == nil else { throw unverifiedSession }
            return nil
        } catch {
            try Task.checkCancellation()
            throw unverifiedSession
        }

        let result = try? await client.authUserResponse(serverURL: serverURL, accessToken: session.accessToken, fetch: fetch)
        try Task.checkCancellation()
        guard let current = client.auth.currentSession, current.user.id == session.user.id,
              current.accessToken == session.accessToken else { throw unverifiedSession }
        guard let (data, response) = result, let response = response as? HTTPURLResponse else { throw unverifiedSession }
        if [401, 403, 404].contains(response.statusCode), let code = supabaseStructuredErrorCode(in: data),
           ["session_not_found", "user_not_found"].contains(code) {
            return nil
        }
        guard response.statusCode == 200,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = fields["id"] as? String, UUID(uuidString: id) == session.user.id else { throw unverifiedSession }
        return accountSession(session)
    }

    func verifiedViewerID() async throws -> UUID? {
        try await restoreSession()?.userID
    }

    private var unverifiedSession: LiftRankServiceError {
        .server("Couldn’t verify your account. Check your connection and try again.")
    }

    func signInAnonymously() async throws -> AccountSession {
        do { return accountSession(try await client.auth.signInAnonymously()) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func addEmailToGuestAccount(email: String, password: String) async throws -> AccountSession {
        do {
            let current = try await client.auth.session
            guard current.user.isAnonymous else { throw LiftRankServiceError.permissionDenied }
            _ = try await client.auth.update(
                user: UserAttributes(email: email, password: password),
                redirectTo: SupabaseConfiguration.authCallbackURL
            )
            return accountSession(try await client.auth.session)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func signUp(email: String, password: String) async throws -> AccountSession {
        do {
            let response = try await client.auth.signUp(email: email, password: password)
            if let session = response.session { return accountSession(session) }
            return AccountSession(userID: response.user.id, email: response.user.email, expiresAt: nil)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func resendConfirmation(email: String) async throws {
        do {
            try await client.auth.resend(
                email: email,
                type: .signup,
                emailRedirectTo: SupabaseConfiguration.authCallbackURL
            )
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func signIn(email: String, password: String) async throws -> AccountSession {
        do {
            let session = try await client.auth.signIn(email: email, password: password)
            if client.auth.currentSession?.user.id != session.user.id {
                _ = try await client.auth.setSession(
                    accessToken: session.accessToken,
                    refreshToken: session.refreshToken
                )
            }
            return accountSession(session)
        }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func requestPasswordReset(email: String) async throws {
        do { try await client.auth.resetPasswordForEmail(email, redirectTo: SupabaseConfiguration.passwordRecoveryCallbackURL) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func handleAuthCallback(_ url: URL) async throws -> AccountSession {
        do { return accountSession(try await client.auth.session(from: url)) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func updatePassword(_ password: String) async throws {
        do { _ = try await client.auth.update(user: UserAttributes(password: password)) }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func signInWithApple(identityToken: String, nonce: String) async throws -> AccountSession {
        do {
            let session = try await client.auth.signInWithIdToken(
                credentials: OpenIDConnectCredentials(provider: .apple, idToken: identityToken, nonce: nonce)
            )
            return accountSession(session)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

#if DEBUG
    func signInDemo() async throws -> UserProfile { MockData.emptyProfile }
#endif

    func signOut() async throws {
        do { try await client.auth.signOut() }
        catch {
            // Supabase removes the local session before attempting remote revocation.
            guard client.auth.currentSession != nil else { throw LocalSignOutCompleted() }
            throw SupabaseServiceErrorMapper.map(error)
        }
    }

    private func accountSession(_ session: Session) -> AccountSession {
        AccountSession(
            userID: session.user.id,
            email: session.user.email,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(session.expiresAt)),
            isGuest: session.user.isAnonymous
        )
    }
}

private struct ProfileDTO: Codable {
    let id: UUID
    let username: String
    let displayName: String
    let bio: String
    let avatarPath: String?
    let onboardingCompleted: Bool

    enum CodingKeys: String, CodingKey {
        case id, username, bio
        case displayName = "display_name"
        case avatarPath = "avatar_path"
        case onboardingCompleted = "onboarding_completed"
    }
}

private struct PrivateDetailsDTO: Codable {
    let userID: UUID
    let birthDate: String?
    let sexCategory: String?
    let preferredUnit: String
    let heightCM: Double?
    let bodyweightPounds: Double?
    let city: String?
    let region: String?
    let countryCode: String?
    let cityID: UUID?
    let yearsExperience: Int?
    let experienceLevel: String?
    let trainingFocus: TrainingFocus?

    enum CodingKeys: String, CodingKey {
        case city, region
        case cityID = "city_id"
        case userID = "user_id"
        case birthDate = "birth_date"
        case sexCategory = "sex_category"
        case preferredUnit = "preferred_unit"
        case heightCM = "height_cm", bodyweightPounds = "bodyweight_lb"
        case countryCode = "country_code"
        case yearsExperience = "years_experience"
        case experienceLevel = "experience_level"
        case trainingFocus = "training_focus"
    }
}

private struct PrivacyDTO: Codable {
    let userID: UUID
    let profileAudience: String
    let ageBandAudience: String
    let divisionAudience: String
    let bodyweightAudience: String
    let locationAudience: String
    let gymAudience: String
    let friendListAudience: String
    let showLiftVideos: Bool?
    let workoutStatsAudience: String?
    let shareWorkoutComparisons: Bool?
    let shareWorkoutStartsWithFriends: Bool?
    let sharePRsWithFriends: Bool?
    let gymOvertakeAlerts: Bool?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case profileAudience = "profile_audience"
        case ageBandAudience = "age_band_audience"
        case divisionAudience = "division_audience"
        case bodyweightAudience = "bodyweight_audience"
        case locationAudience = "location_audience"
        case gymAudience = "gym_audience"
        case friendListAudience = "friend_list_audience"
        case showLiftVideos = "show_lift_videos"
        case workoutStatsAudience = "workout_stats_audience"
        case shareWorkoutComparisons = "share_workout_comparisons"
        case shareWorkoutStartsWithFriends = "share_workout_starts_with_friends"
        case sharePRsWithFriends = "share_prs_with_friends"
        case gymOvertakeAlerts = "gym_overtake_alerts"
    }
}

private struct SharedWorkoutStatsDTO: Decodable {
    let workoutCount: Int
    let recentWorkoutCount: Int
    let latestWorkoutAt: Date?

    enum CodingKeys: String, CodingKey {
        case workoutCount = "workout_count"
        case recentWorkoutCount = "recent_workout_count"
        case latestWorkoutAt = "latest_workout_at"
    }
}

private struct FriendTrainingActivityDTO: Decodable {
    let id: UUID
    let ownerID: UUID
    let displayName: String
    let kind: String
    let sourceID: UUID
    let occurredAt: Date

    enum CodingKeys: String, CodingKey {
        case id, kind
        case ownerID = "owner_id"
        case displayName = "display_name"
        case sourceID = "source_id"
        case occurredAt = "occurred_at"
    }
}

struct ProfileCardDTO: Codable {
    let id: UUID
    let username: String
    let displayName: String
    let bio: String
    let avatarPath: String?
    let ageBand: String?
    let sexCategory: String?
    let city: String?
    let region: String?
    let countryCode: String?
    let primaryGymID: UUID?
    let primaryGymName: String?
    let bodyweightPounds: Double?
    let bodyweightLastUpdatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, username, bio, city, region
        case displayName = "display_name"
        case avatarPath = "avatar_path"
        case ageBand = "age_band"
        case sexCategory = "sex_category"
        case countryCode = "country_code"
        case primaryGymID = "primary_gym_id"
        case primaryGymName = "primary_gym_name"
        case bodyweightPounds = "bodyweight_pounds"
        case bodyweightLastUpdatedAt = "bodyweight_last_updated_at"
    }
}

private struct BodyweightRecordDTO: Decodable {
    let id: UUID
    let userID: UUID
    let weight: Double
    let recordedAt: String
    let notes: String

    enum CodingKeys: String, CodingKey {
        case id, weight, notes
        case userID = "user_id"
        case recordedAt = "recorded_at"
    }
}

private struct WaistMeasurementDTO: Codable {
    let id: UUID
    let owner_id: UUID
    let measured_on: String
    let waist_cm: Decimal

    init(_ measurement: WaistMeasurement) {
        id = measurement.id
        owner_id = measurement.ownerID
        measured_on = measurement.measuredOn
        waist_cm = measurement.centimeters
    }

    func measurement(ownerID: UUID) throws -> WaistMeasurement {
        guard owner_id == ownerID else { throw LiftRankServiceError.sessionExpired }
        guard let tenths = WaistMeasurement.tenths(from: waist_cm) else {
            throw LiftRankServiceError.server("A saved waist measurement could not be read.")
        }
        let measurement = WaistMeasurement(id: id, ownerID: owner_id, measuredOn: measured_on, tenthsOfCentimeter: tenths)
        guard measurement.isValid else { throw LiftRankServiceError.server("A saved waist measurement could not be read.") }
        return measurement
    }
}

private struct WaistMeasurementChanges: Encodable {
    let measured_on: String
    let waist_cm: Decimal
}

@MainActor
final class SupabaseProfileService: ProfileService {
    private let client: SupabaseClient
    private let fetch: PostgrestClient.FetchHandler

    init(
        client: SupabaseClient,
        fetch: @escaping PostgrestClient.FetchHandler = { try await URLSession.shared.data(for: $0) }
    ) {
        self.client = client
        self.fetch = fetch
    }

    func authenticatedProfile() async throws -> AuthenticatedProfile {
        do {
            var userID: UUID?
            for attempt in 0..<5 {
                do {
                    userID = try await client.auth.session.user.id
                    break
                } catch {
                    if attempt == 4 { throw error }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            guard let userID else { throw LiftRankServiceError.sessionExpired }
            let database = try await client.ownerBoundDatabase(ownerID: userID, fetch: fetch)
            let profile: ProfileDTO = try await database.from("profiles").select("id,username,display_name,bio,avatar_path,onboarding_completed").eq("id", value: userID).single().execute().value
            let details: PrivateDetailsDTO = try await database.from("profile_private_details").select().eq("user_id", value: userID).single().execute().value
            let privacy: PrivacyDTO = try await database.from("profile_privacy").select().eq("user_id", value: userID).single().execute().value
            guard client.auth.currentSession?.user.id == userID,
                  profile.id == userID, details.userID == userID, privacy.userID == userID else {
                throw LiftRankServiceError.sessionExpired
            }
            return try map(profile: profile, details: details, privacy: privacy)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func currentProfile() async throws -> UserProfile {
        let remote = try await authenticatedProfile()
        return userProfile(remote)
    }

    func fetchBodyweightHistory(ownerID: UUID) async throws -> BodyweightHistorySnapshot {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let pageSize = 500
            var records: [BodyweightRecordDTO] = []
            var offset = 0
            while true {
                let page: [BodyweightRecordDTO] = try await database.from("bodyweight_records")
                    .select()
                    .eq("user_id", value: ownerID)
                    .order("recorded_at", ascending: true)
                    .order("id")
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                guard page.allSatisfy({ $0.userID == ownerID }) else { throw LiftRankServiceError.sessionExpired }
                records.append(contentsOf: page)
                guard page.count == pageSize else { break }
                offset += pageSize
            }
            let entries = try records.enumerated().map { index, record in
                BodyweightEntry(
                    id: record.id, week: index + 1, targetDate: try BodyweightTimestamp.parse(record.recordedAt),
                    actual: record.weight, notes: record.notes
                )
            }
            let current: CurrentBodyweightDTO = try await database.from("profile_private_details")
                .select("bodyweight_lb").eq("user_id", value: ownerID).single().execute().value
            return BodyweightHistorySnapshot(entries: entries, currentPounds: current.bodyweight_lb)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func saveBodyweightEntry(_ entry: BodyweightEntry, original: BodyweightEntry?, ownerID: UUID) async throws {
        guard let weight = entry.actual, weight.isFinite, weight > 0 else {
            throw LiftRankServiceError.invalidInput("Enter a valid measurement.")
        }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            if let original {
                guard original.id == entry.id else { throw LiftRankServiceError.invalidInput("The measurement changed.") }
                var changes: [String: AnyJSON] = [:]
                var expected: [String: AnyJSON] = [:]
                if original.actual != weight {
                    guard let previous = original.actual, previous.isFinite, previous > 0 else {
                        throw BodyweightCheckInConflict.unavailable
                    }
                    changes["weight"] = .double(weight)
                    expected["weight"] = .double(previous)
                }
                if original.targetDate != entry.targetDate {
                    changes["recorded_at"] = .string(BodyweightTimestamp.format(entry.targetDate))
                    expected["recorded_at"] = .string(BodyweightTimestamp.format(original.targetDate))
                }
                if original.notes != entry.notes {
                    changes["notes"] = .string(entry.notes)
                    expected["notes"] = .string(original.notes)
                }
                try await database.rpc(
                    "patch_own_bodyweight_checkin", params: PatchBodyweightCheckInParameters(
                        target_record_id: entry.id, changes: changes, expected: expected
                    )
                ).execute()
            } else {
                try await database.rpc(
                    "save_bodyweight_checkin", params: SaveBodyweightCheckInParameters(
                        id: entry.id, weight: weight, recordedAt: BodyweightTimestamp.format(entry.targetDate), notes: entry.notes
                    )
                ).execute()
            }
        } catch let error as BodyweightCheckInConflict { throw error }
        catch let error as PostgrestError where error.code == "40001" { throw BodyweightCheckInConflict.changed }
        catch let error as PostgrestError where error.code == "P0002" { throw BodyweightCheckInConflict.unavailable }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deleteBodyweightEntry(id: UUID, ownerID: UUID) async throws {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            try await database.rpc("delete_bodyweight_checkin", params: ["p_id": id]).execute()
        } catch let error as PostgrestError where error.code == "P0002" { throw BodyweightCheckInConflict.unavailable }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func waistMeasurements(ownerID: UUID) async throws -> [WaistMeasurement] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            var history: [WaistMeasurement] = []
            var lastID: UUID?
            while true {
                try Task.checkCancellation()
                let query = database.from("waist_measurements").select().eq("owner_id", value: ownerID)
                if let lastID { query.gt("id", value: lastID) }
                let rows: [WaistMeasurementDTO] = try await query.order("id").limit(500).execute().value
                guard let nextID = rows.last?.id else { return history }
                if let lastID, nextID.uuidString <= lastID.uuidString {
                    throw LiftRankServiceError.server("Waist history could not be loaded.")
                }
                history.append(contentsOf: try rows.map { try $0.measurement(ownerID: ownerID) })
                // A server row cap may be smaller than the requested page size.
                lastID = nextID
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func saveWaistMeasurement(_ measurement: WaistMeasurement, original: WaistMeasurement?, ownerID: UUID) async throws {
        guard measurement.ownerID == ownerID,
              original.map({ $0.ownerID == ownerID && $0.id == measurement.id && $0.isValid }) ?? true else {
            throw LiftRankServiceError.sessionExpired
        }
        guard measurement.isValid else { throw LiftRankServiceError.invalidInput("Enter 1–300 cm with up to one decimal place.") }

        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let writeError: Error?
            do {
                let rows: [WaistMeasurementDTO]
                if let original {
                    rows = try await database.from("waist_measurements")
                        .update(WaistMeasurementChanges(measured_on: measurement.measuredOn, waist_cm: measurement.centimeters))
                        .eq("owner_id", value: ownerID)
                        .eq("id", value: original.id)
                        .eq("measured_on", value: original.measuredOn)
                        .eq("waist_cm", value: NSDecimalNumber(decimal: original.centimeters).stringValue)
                        .select().execute().value
                } else {
                    rows = try await database.from("waist_measurements")
                        .insert(WaistMeasurementDTO(measurement)).select().execute().value
                }
                if rows.count == 1, try rows[0].measurement(ownerID: ownerID) == measurement { return }
                writeError = nil
            } catch {
                guard shouldCheckWaistWrite(error) else { throw error }
                writeError = error
            }

            let saved = try await waistMeasurement(id: measurement.id, ownerID: ownerID, database: database)
            if saved == measurement { return }
            if saved != original { throw WaistMeasurementConflict.changed }
            if (writeError as? PostgrestError)?.code == "23505" { throw WaistMeasurementConflict.dateOccupied }
            if let writeError { throw writeError }
            throw WaistMeasurementConflict.changed
        } catch let error as WaistMeasurementConflict { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deleteWaistMeasurement(_ original: WaistMeasurement, ownerID: UUID) async throws {
        guard original.ownerID == ownerID, original.isValid else { throw LiftRankServiceError.sessionExpired }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: ownerID, fetch: fetch)
            let writeError: Error?
            do {
                let rows: [WaistMeasurementDTO] = try await database.from("waist_measurements")
                    .delete()
                    .eq("owner_id", value: ownerID)
                    .eq("id", value: original.id)
                    .eq("measured_on", value: original.measuredOn)
                    .eq("waist_cm", value: NSDecimalNumber(decimal: original.centimeters).stringValue)
                    .select().execute().value
                if rows.count == 1, try rows[0].measurement(ownerID: ownerID) == original { return }
                writeError = nil
            } catch {
                guard shouldCheckWaistWrite(error) else { throw error }
                writeError = error
            }

            let saved = try await waistMeasurement(id: original.id, ownerID: ownerID, database: database)
            if saved == nil { return }
            if saved == original, let writeError { throw writeError }
            throw WaistMeasurementConflict.changed
        } catch let error as WaistMeasurementConflict { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func waistMeasurement(id: UUID, ownerID: UUID, database: PostgrestClient) async throws -> WaistMeasurement? {
        try Task.checkCancellation()
        let rows: [WaistMeasurementDTO] = try await database.from("waist_measurements").select()
            .eq("id", value: id).eq("owner_id", value: ownerID).limit(2).execute().value
        guard rows.count <= 1, rows.first.map({ $0.id == id }) ?? true else {
            throw LiftRankServiceError.server("The change could not be confirmed. Check your waist history.")
        }
        return try rows.first?.measurement(ownerID: ownerID)
    }

    private func shouldCheckWaistWrite(_ error: Error) -> Bool {
        if (error as? PostgrestError)?.code == "23505" { return true }
        guard let error = error as? URLError else { return false }
        return error.code == .timedOut || error.code == .networkConnectionLost
    }

    func updateProfile(_ profile: UserProfile) async throws -> UserProfile {
        let existing = try await authenticatedProfile()
        let draft = ProfileDraft(
            username: profile.username, displayName: profile.displayName, bio: profile.bio ?? existing.bio,
            avatarPath: profile.avatarPath,
            preferredUnit: profile.preferredUnit, birthDate: existing.birthDate,
            sexCategory: profile.sexCategory, heightCentimeters: profile.heightInches * 2.54,
            bodyweightPounds: profile.bodyweightPounds,
            cityID: profile.cityID,
            city: profile.city, region: profile.state, countryCode: existing.countryCode ?? "US",
            yearsExperience: profile.yearsExperience, experienceLevel: profile.experienceLevel,
            privacy: existing.privacy,
            completesOnboarding: existing.onboardingCompleted,
            trainingFocus: profile.trainingFocus
        )
        return userProfile(try await saveProfile(draft))
    }

    func saveSettings(_ settings: ProfileSettingsSnapshot, expected: ProfileSettingsSnapshot) async throws -> AuthenticatedProfile {
        do {
            let changes = settings.changes(from: expected)
            if !changes.isEmpty {
                try await client.rpc("save_own_settings", params: [
                    "changes": changes,
                    "expected": expected.fields.filter { changes.keys.contains($0.key) }
                ]).execute()
            }
            return try await authenticatedProfile()
        } catch let error as PostgrestError where error.code == "40001" {
            throw LiftRankServiceError.server("These settings changed on another device. Use Reload saved settings to review them before editing again.")
        } catch {
            throw SupabaseServiceErrorMapper.map(error)
        }
    }

    func saveProfile(_ draft: ProfileDraft) async throws -> AuthenticatedProfile {
        do {
            try await client.rpc("save_own_profile_mobile", params: ["profile": SaveProfileParameters(draft: draft)]).execute()
            let saved: AuthenticatedProfile
            do {
                saved = try await authenticatedProfile()
            } catch {
                throw LiftRankServiceError.server("Your changes were saved, but the updated profile couldn't be loaded. Retry to refresh it.")
            }
            guard (saved.privacy.shareWorkoutComparisons ?? false) == (draft.privacy.shareWorkoutComparisons ?? false),
                  (saved.privacy.workoutStatsAudience ?? .privateProfile) == (draft.privacy.workoutStatsAudience ?? .privateProfile),
                  (saved.privacy.shareWorkoutStartsWithFriends ?? false) == (draft.privacy.shareWorkoutStartsWithFriends ?? false),
                  (saved.privacy.sharePRsWithFriends ?? false) == (draft.privacy.sharePRsWithFriends ?? false) else {
                throw LiftRankServiceError.server("Training sharing choices were not saved. Update the server before sharing them.")
            }
            return saved
        } catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func strengthGoalTargets() async throws -> [String: Double]? {
        do {
            let user = try await client.auth.user()
            guard let value = user.userMetadata["strength_goal_targets_kg"] else { return nil }
            let targets = try JSONDecoder().decode([String: Double].self, from: JSONEncoder().encode(value))
            guard targets.values.allSatisfy({ $0.isFinite && $0 > 0 }) else {
                throw LiftRankServiceError.server("The saved strength goals could not be read.")
            }
            return targets
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func saveStrengthGoalTargets(_ targets: [String: Double]) async throws {
        guard targets.values.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw LiftRankServiceError.invalidInput("Strength targets must be greater than zero.")
        }
        do {
            _ = try await client.auth.update(user: UserAttributes(data: [
                "strength_goal_targets_kg": .object(targets.mapValues { .double($0) })
            ]))
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func saveTrainingGoals(_ goalIDs: [String]) async throws {
        do {
            try await client.rpc("replace_own_training_goals", params: ["goal_ids": goalIDs]).execute()
        } catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func changeUsername(currentUsername: String, newUsername: String) async throws -> String {
        let normalized = newUsername.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard normalized.range(of: "^[a-z0-9_]{3,24}$", options: .regularExpression) != nil else {
            throw LiftRankServiceError.invalidInput("Use 3–24 lowercase letters, numbers, or underscores.")
        }
        do {
            let value: String = try await client.rpc(
                "change_username",
                params: ["current_username": currentUsername, "desired_username": normalized]
            ).execute().value
            return value
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func hasPublicProfileLink(userID: UUID, viewerID: UUID) async throws -> Bool {
        struct PublicID: Decodable { let id: UUID }
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let rows: [PublicID] = try await database.rpc("get_public_profile_card", params: ["target_user_id": userID])
                .select("id").execute().value
            return rows.count == 1 && rows.first?.id == userID
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func profileCard(userID: UUID, viewerID: UUID?) async throws -> PublicProfileCard {
        do {
            let dto: ProfileCardDTO
            if let viewerID {
                let database = try await client.ownerBoundDatabase(ownerID: viewerID)
                dto = try await database.rpc("get_profile_card", params: ["target_user_id": userID]).single().execute().value
            } else {
                dto = try await client.rpc("get_profile_card", params: ["target_user_id": userID]).single().execute().value
            }
            guard dto.id == userID else { throw LiftRankServiceError.permissionDenied }
            return PublicProfileCard(
                id: dto.id, username: dto.username, displayName: dto.displayName, bio: dto.bio,
                avatarPath: dto.avatarPath, ageBand: dto.ageBand,
                sexCategory: sex(dto.sexCategory), city: dto.city, region: dto.region,
                countryCode: dto.countryCode, primaryGymID: dto.primaryGymID,
                primaryGymName: dto.primaryGymName,
                bodyweightPounds: dto.bodyweightPounds,
                bodyweightLastUpdatedAt: dto.bodyweightLastUpdatedAt
            )
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func sharedWorkoutStats(userID: UUID) async throws -> SharedWorkoutStats? {
        do {
            let rows: [SharedWorkoutStatsDTO] = try await client
                .rpc("get_shared_workout_stats", params: ["target_user_id": userID])
                .execute()
                .value
            guard let row = rows.first else { return nil }
            return SharedWorkoutStats(
                workoutCount: row.workoutCount,
                recentWorkoutCount: row.recentWorkoutCount,
                latestWorkoutAt: row.latestWorkoutAt
            )
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func recordFriendWorkoutStart(workoutID: UUID, ownerID: UUID) async throws {
        do {
            try await client.rpc("record_friend_workout_start", params: [
                "workout_id": workoutID,
                "expected_owner_id": ownerID
            ]).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func recordFriendTopLift(liftID: UUID) async throws {
        do {
            try await client.rpc("record_friend_top_lift", params: ["lift_id": liftID]).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func friendTrainingActivity() async throws -> [FriendTrainingActivity] {
        do {
            let rows: [FriendTrainingActivityDTO] = try await client
                .rpc("get_friend_training_activity")
                .execute()
                .value
            let liftIDs = rows.filter { $0.kind == FriendTrainingActivityKind.topLift.rawValue }.map(\.sourceID)
            let sharedLifts = try await SupabaseLiftService(client: client).submissions(ids: liftIDs)
            return try rows.compactMap { row in
                guard let kind = FriendTrainingActivityKind(rawValue: row.kind) else {
                    throw LiftRankServiceError.server("Friend activity contains an unsupported event.")
                }
                let lift = sharedLifts.first { $0.id == row.sourceID && $0.userID == row.ownerID }
                // A lift can become private or disappear between the activity and detail reads.
                if kind == .topLift && lift == nil { return nil }
                return FriendTrainingActivity(
                    id: row.id, ownerID: row.ownerID, displayName: row.displayName,
                    kind: kind, sourceID: row.sourceID, occurredAt: row.occurredAt, lift: lift
                )
            }
        } catch let error as LiftRankServiceError { throw error }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func profileCards(userIDs: [UUID]) async throws -> [PublicProfileCard] {
        guard !userIDs.isEmpty else { return [] }
        do {
            let rows: [ProfileCardDTO] = try await client.rpc(
                "get_profile_cards",
                params: ["target_user_ids": userIDs]
            ).execute().value
            return rows.map(mapProfileCard)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func mapProfileCard(_ dto: ProfileCardDTO) -> PublicProfileCard {
        PublicProfileCard(
            id: dto.id, username: dto.username, displayName: dto.displayName, bio: dto.bio,
            avatarPath: dto.avatarPath, ageBand: dto.ageBand,
            sexCategory: sex(dto.sexCategory), city: dto.city, region: dto.region,
            countryCode: dto.countryCode, primaryGymID: dto.primaryGymID,
            primaryGymName: dto.primaryGymName,
            bodyweightPounds: dto.bodyweightPounds,
            bodyweightLastUpdatedAt: dto.bodyweightLastUpdatedAt
        )
    }

    func uploadProfileAvatar(avatarPath: String, fullImageURL: URL, thumbnailURL: URL) async throws -> String {
        do {
            let userPath = try await client.auth.session.user.id.uuidString.lowercased()
            let normalizedPath = "\(userPath)/avatar"
            try await client.storage.from("profile-avatars").upload(
                "\(normalizedPath)/avatar-full.jpg",
                fileURL: fullImageURL,
                options: FileOptions(cacheControl: "3600", contentType: "image/jpeg", upsert: true)
            )
            try await client.storage.from("profile-avatars").upload(
                "\(normalizedPath)/avatar-thumb.jpg",
                fileURL: thumbnailURL,
                options: FileOptions(cacheControl: "3600", contentType: "image/jpeg", upsert: true)
            )
            try await client.from("profiles")
                .update(ProfileAvatarPathUpdate(avatarPath: normalizedPath))
                .eq("id", value: try await client.auth.session.user.id)
                .execute()
            return normalizedPath
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func downloadProfileAvatar(avatarPath: String) async throws -> ProfileAvatarDownload? {
        do {
            let fullURL = try await client.storage.from("profile-avatars")
                .createSignedURL(path: "\(avatarPath)/avatar-full.jpg", expiresIn: 300)
            let thumbURL = try await client.storage.from("profile-avatars")
                .createSignedURL(path: "\(avatarPath)/avatar-thumb.jpg", expiresIn: 300)
            let (fullImageData, _) = try await URLSession.shared.data(from: fullURL)
            let thumbnailData = try? await URLSession.shared.data(from: thumbURL).0
            return ProfileAvatarDownload(fullImageData: fullImageData, thumbnailData: thumbnailData)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func removeProfileAvatar(avatarPath: String?) async throws {
        guard let avatarPath else { return }
        do {
            try await client.storage.from("profile-avatars").remove(paths: [
                "\(avatarPath)/avatar-full.jpg",
                "\(avatarPath)/avatar-thumb.jpg"
            ])
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func map(profile: ProfileDTO, details: PrivateDetailsDTO, privacy: PrivacyDTO) throws -> AuthenticatedProfile {
        guard let profileAudience = PrivacyAudience(rawValue: privacy.profileAudience),
              let ageBandAudience = PrivacyAudience(rawValue: privacy.ageBandAudience),
              let divisionAudience = PrivacyAudience(rawValue: privacy.divisionAudience),
              let bodyweightAudience = PrivacyAudience(rawValue: privacy.bodyweightAudience),
              let locationAudience = PrivacyAudience(rawValue: privacy.locationAudience),
              let gymAudience = PrivacyAudience(rawValue: privacy.gymAudience),
              let friendListAudience = PrivacyAudience(rawValue: privacy.friendListAudience),
              let showLiftVideos = privacy.showLiftVideos,
              privacy.workoutStatsAudience == nil || privacy.workoutStatsAudience.flatMap(PrivacyAudience.init(rawValue:)) != nil else {
            throw LiftRankServiceError.server("Your privacy settings could not be loaded. Update the app or try again.")
        }
        return AuthenticatedProfile(
            id: profile.id, username: profile.username, displayName: profile.displayName,
            bio: profile.bio, avatarPath: profile.avatarPath,
            onboardingCompleted: profile.onboardingCompleted,
            preferredUnit: details.preferredUnit == "kg" ? .kilograms : .pounds,
            birthDate: details.birthDate.flatMap { ISO8601DateFormatter.liftRankDate.date(from: $0) },
            sexCategory: sex(details.sexCategory), heightCentimeters: details.heightCM,
            bodyweightPounds: details.bodyweightPounds,
            city: details.city, region: details.region, countryCode: details.countryCode, cityID: details.cityID,
            yearsExperience: details.yearsExperience,
            experienceLevel: details.experienceLevel.flatMap { value in ExperienceLevel.allCases.first { $0.rawValue.lowercased() == value } },
            privacy: ProfilePrivacySettings(
                profileAudience: profileAudience,
                ageBandAudience: ageBandAudience,
                divisionAudience: divisionAudience,
                bodyweightAudience: bodyweightAudience,
                locationAudience: locationAudience,
                gymAudience: gymAudience,
                friendListAudience: friendListAudience,
                showLiftVideos: showLiftVideos,
                workoutStatsAudience: privacy.workoutStatsAudience.flatMap(PrivacyAudience.init(rawValue:)) ?? .privateProfile,
                shareWorkoutComparisons: privacy.shareWorkoutComparisons ?? false,
                shareWorkoutStartsWithFriends: privacy.shareWorkoutStartsWithFriends ?? false,
                sharePRsWithFriends: privacy.sharePRsWithFriends ?? false,
                gymOvertakeAlerts: privacy.gymOvertakeAlerts
            ),
            trainingFocus: details.trainingFocus
        )
    }

    private func userProfile(_ remote: AuthenticatedProfile) -> UserProfile {
        SupabaseProfileMapper.authenticated(remote)
    }

    private func sex(_ value: String?) -> SexCategory? {
        guard let value else { return nil }
        return SexCategory.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
    }
}

private struct CurrentBodyweightDTO: Decodable {
    let bodyweight_lb: Double?
}

private struct PatchBodyweightCheckInParameters: Encodable {
    let target_record_id: UUID
    let changes: [String: AnyJSON]
    let expected: [String: AnyJSON]
}

private enum BodyweightTimestamp {
    // PostgreSQL compares expected dates at microsecond precision. Preserve the wire fraction
    // separately from ISO 8601 formatter APIs that round fractional seconds to milliseconds.
    static func parse(_ timestamp: String) throws -> Date {
        guard let dot = timestamp.firstIndex(of: ".") else { return try Date.ISO8601FormatStyle().parse(timestamp) }
        let start = timestamp.index(after: dot)
        let end = timestamp[start...].firstIndex { !$0.isNumber } ?? timestamp.endIndex
        let seconds = try Date.ISO8601FormatStyle().parse(String(timestamp[..<dot]) + timestamp[end...])
        guard let fraction = Double("0." + timestamp[start..<end]) else {
            throw LiftRankServiceError.server("A measurement date could not be read.")
        }
        return seconds.addingTimeInterval(fraction)
    }

    static func format(_ date: Date) -> String {
        let micros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        let fraction = (micros % 1_000_000 + 1_000_000) % 1_000_000
        let seconds = Date(timeIntervalSince1970: Double((micros - fraction) / 1_000_000))
        return String(Date.ISO8601FormatStyle().format(seconds).dropLast()) + String(format: ".%06lldZ", fraction)
    }
}

private struct SaveBodyweightCheckInParameters: Encodable {
    let id: UUID
    let weight: Double
    let recordedAt: String
    let notes: String

    enum CodingKeys: String, CodingKey {
        case id = "p_id"
        case weight = "p_weight"
        case recordedAt = "p_recorded_at"
        case notes = "p_notes"
    }
}

private struct ProfileAvatarPathUpdate: Encodable {
    let avatarPath: String?
    enum CodingKeys: String, CodingKey { case avatarPath = "avatar_path" }
}

struct SaveProfileParameters: Encodable {
    let newDisplayName: String
    let newBio: String
    let newPreferredUnit: String
    let newBirthDate: String?
    let newSexCategory: String?
    let newHeightCM: Double?
    let newCityID: UUID?
    let newCity: String
    let newRegion: String
    let newCountryCode: String
    let newYearsExperience: Int?
    let newExperienceLevel: String?
    let newProfileAudience: String
    let newAgeBandAudience: String
    let newDivisionAudience: String
    let newLocationAudience: String
    let newGymAudience: String
    let newFriendListAudience: String
    let completeOnboarding: Bool
    let newBodyweightAudience: String
    let newShowLiftVideos: Bool
    let newShareWorkoutComparisons: Bool
    let newWorkoutStatsAudience: String
    let newShareWorkoutStartsWithFriends: Bool
    let newSharePRsWithFriends: Bool
    let newBodyweightPounds: Double?
    let newTrainingFocus: TrainingFocus?
    let newAvatarPath: String?
    let updatesPrimaryGym: Bool
    let newPrimaryGymID: UUID?

    enum CodingKeys: String, CodingKey {
        case newDisplayName = "new_display_name", newBio = "new_bio"
        case newPreferredUnit = "new_preferred_unit", newBirthDate = "new_birth_date"
        case newSexCategory = "new_sex_category", newHeightCM = "new_height_cm"
        case newCityID = "new_city_id", newCity = "new_city", newRegion = "new_region", newCountryCode = "new_country_code"
        case newYearsExperience = "new_years_experience", newExperienceLevel = "new_experience_level"
        case newProfileAudience = "new_profile_audience", newAgeBandAudience = "new_age_band_audience"
        case newDivisionAudience = "new_division_audience", newLocationAudience = "new_location_audience"
        case newGymAudience = "new_gym_audience", newFriendListAudience = "new_friend_list_audience"
        case completeOnboarding = "complete_onboarding"
        case newBodyweightAudience = "new_bodyweight_audience", newShowLiftVideos = "new_show_lift_videos"
        case newShareWorkoutComparisons = "new_share_workout_comparisons"
        case newWorkoutStatsAudience = "new_workout_stats_audience"
        case newShareWorkoutStartsWithFriends = "new_share_workout_starts_with_friends"
        case newSharePRsWithFriends = "new_share_prs_with_friends"
        case newBodyweightPounds = "new_bodyweight_pounds", newTrainingFocus = "new_training_focus"
        case newAvatarPath = "new_avatar_path", updatesPrimaryGym = "updates_primary_gym", newPrimaryGymID = "new_primary_gym_id"
    }

    init(draft: ProfileDraft) {
        newDisplayName = draft.displayName
        newBio = draft.bio
        newPreferredUnit = draft.preferredUnit.shortLabel
        newBirthDate = draft.birthDate.map { ISO8601DateFormatter.liftRankDate.string(from: $0) }
        newSexCategory = draft.sexCategory?.rawValue.lowercased()
        newHeightCM = draft.heightCentimeters
        newCityID = draft.cityID
        newCity = draft.city
        newRegion = draft.region
        newCountryCode = draft.countryCode
        newYearsExperience = draft.yearsExperience
        newExperienceLevel = draft.experienceLevel?.rawValue.lowercased()
        newProfileAudience = draft.privacy.profileAudience.rawValue
        newAgeBandAudience = draft.privacy.ageBandAudience.rawValue
        newDivisionAudience = draft.privacy.divisionAudience.rawValue
        newLocationAudience = draft.privacy.locationAudience.rawValue
        newGymAudience = draft.privacy.gymAudience.rawValue
        newFriendListAudience = draft.privacy.friendListAudience.rawValue
        completeOnboarding = draft.completesOnboarding
        newBodyweightAudience = draft.privacy.bodyweightAudience.rawValue
        newShowLiftVideos = draft.privacy.showLiftVideos
        newShareWorkoutComparisons = draft.privacy.shareWorkoutComparisons ?? false
        newWorkoutStatsAudience = (draft.privacy.workoutStatsAudience ?? .privateProfile).rawValue
        newShareWorkoutStartsWithFriends = draft.privacy.shareWorkoutStartsWithFriends ?? false
        newSharePRsWithFriends = draft.privacy.sharePRsWithFriends ?? false
        newBodyweightPounds = draft.bodyweightPounds
        newTrainingFocus = draft.trainingFocus
        newAvatarPath = draft.avatarPath
        updatesPrimaryGym = draft.updatesPrimaryGym
        newPrimaryGymID = draft.primaryGymID
    }
}

private extension ISO8601DateFormatter {
    static let liftRankDate: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }()
}
