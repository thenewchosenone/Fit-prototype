import XCTest
import Supabase
import SwiftData
import UIKit
import AVFoundation
@testable import LiftRank

@MainActor
private final class TestSessionAuthenticationService: AuthenticationService {
    var isConfigured = true
    var isDemoMode = false
    var restoredSession: AccountSession?
    var signInSession: AccountSession
    var restoreRequest: (() async throws -> AccountSession?)?
    var signOutRequest: (() async throws -> Void)?
    private(set) var signOutCount = 0

    init(session: AccountSession) {
        signInSession = session
        restoredSession = session
    }

    func restoreSession() async throws -> AccountSession? {
        if let restoreRequest { return try await restoreRequest() }
        return restoredSession
    }
    func signUp(email: String, password: String) async throws -> AccountSession { signInSession }
    func signIn(email: String, password: String) async throws -> AccountSession { signInSession }
    func requestPasswordReset(email: String) async throws {}
    func signInWithApple(identityToken: String, nonce: String) async throws -> AccountSession { signInSession }
    func signInDemo() async throws -> UserProfile { MockData.demoProfile }
    func signOut() async throws {
        signOutCount += 1
        try await signOutRequest?()
    }
}

@MainActor
private final class TestSessionLegalAcceptanceService: LegalAcceptanceService {
    var records: [LegalAcceptanceRecord] = []
    private(set) var acceptedDocuments: [LegalDocument] = []
    let userID: UUID

    init(userID: UUID) { self.userID = userID }

    func acceptances() async throws -> [LegalAcceptanceRecord] { records }

    func accept(documents: [LegalDocument]) async throws {
        acceptedDocuments = documents
        records = documents.map {
            LegalAcceptanceRecord(
                id: UUID(), userID: userID, documentKind: $0.kind.rawValue,
                documentVersion: $0.version, acceptedAt: .now
            )
        }
    }
}

@MainActor
private final class GatedSessionLegalAcceptanceService: LegalAcceptanceService {
    var requestStarted = false
    private var continuation: CheckedContinuation<[LegalAcceptanceRecord], Never>?

    func acceptances() async throws -> [LegalAcceptanceRecord] {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func accept(documents: [LegalDocument]) async throws {}

    func release() {
        continuation?.resume(returning: [])
        continuation = nil
    }
}

@MainActor
private final class TestAccountDeletionService: AccountDeletionService {
    private(set) var deletedOwnerIDs: [UUID] = []
    var request: (() async throws -> Void)?
    func deleteAccount(ownerID: UUID, appleAuthorizationCode: String?) async throws {
        deletedOwnerIDs.append(ownerID)
        try await request?()
    }
}

@MainActor
private final class TestPushNotificationService: NotificationService {
    private(set) var registrations: [PushDeviceRegistration] = []
    private(set) var revokedDeviceIDs: [String] = []
    private(set) var markedIDs: [UUID] = []
    var registrationError: Error?
    var items: [NotificationItem] = []
    func notifications(ownerID: UUID) async throws -> [NotificationItem] { items }
    func markRead(notificationID: UUID, ownerID: UUID) async throws { markedIDs.append(notificationID) }
    func registerDevice(_ registration: PushDeviceRegistration) async throws {
        if let registrationError { throw registrationError }
        registrations.append(registration)
    }
    func revokeDevice(deviceID: String, ownerID: UUID) async throws { revokedDeviceIDs.append(deviceID) }
}

@MainActor
private final class GatedNotificationService: NotificationService {
    var requestStarted = false
    var shouldFail = false
    private(set) var markedIDs: [UUID] = []
    var markRequest: (() async -> Void)?
    private let notificationsToReturn: [NotificationItem]
    private var continuation: CheckedContinuation<Void, Never>?

    init(notifications: [NotificationItem]) {
        notificationsToReturn = notifications
    }

    func notifications(ownerID: UUID) async throws -> [NotificationItem] {
        requestStarted = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
        }
        if shouldFail { throw LiftRankServiceError.server("Simulated notification refresh failure") }
        return notificationsToReturn
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }

    func markRead(notificationID: UUID, ownerID: UUID) async throws {
        markedIDs.append(notificationID)
        await markRequest?()
    }
    func registerDevice(_ registration: PushDeviceRegistration) async throws {}
    func revokeDevice(deviceID: String, ownerID: UUID) async throws {}
}

@MainActor
private final class TestAnalyticsCaptureService: AnalyticsService {
    private(set) var events: [AnalyticsEventRecord] = []
    func track(_ event: AnalyticsEventRecord) async { events.append(event) }
}

@MainActor
final class BackendFoundationTests: XCTestCase {
    func testLeaderboardRPCAlwaysEncodesExactRepetitionArgument() throws {
        func payload(
            repetitionCount: Int?,
            cityIDFilter: UUID? = nil,
            experienceLevelFilter: String? = nil,
            evidenceFilter: String? = nil
        ) throws -> [String: Any] {
            let parameters = LeaderboardParameters(
                exerciseID: "barbell_bench_press",
                rankingType: "Absolute",
                gymID: nil,
                city: nil,
                region: nil,
                country: nil,
                ageBand: nil,
                sexCategory: nil,
                weightMinKG: nil,
                weightMaxKG: nil,
                verifiedOnly: false,
                timeRange: "All time",
                repetitionCount: repetitionCount,
                cityIDFilter: cityIDFilter,
                experienceLevelFilter: experienceLevelFilter,
                evidenceFilter: evidenceFilter
            )
            let data = try JSONEncoder().encode(parameters)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        XCTAssertEqual(try payload(repetitionCount: 5)["repetition_count"] as? Int, 5)
        XCTAssertTrue(try payload(repetitionCount: nil)["repetition_count"] is NSNull)
        XCTAssertTrue(try payload(repetitionCount: nil)["city_id_filter"] is NSNull)
        XCTAssertTrue(try payload(repetitionCount: nil)["experience_level_filter"] is NSNull)
        XCTAssertTrue(try payload(repetitionCount: nil)["evidence_filter"] is NSNull)

        let cityID = try XCTUnwrap(UUID(uuidString: "99000000-0000-4000-8000-000000000301"))
        let filtered = try payload(
            repetitionCount: nil,
            cityIDFilter: cityID,
            experienceLevelFilter: "advanced",
            evidenceFilter: "self_reported"
        )
        XCTAssertEqual(filtered["city_id_filter"] as? String, cityID.uuidString.lowercased())
        XCTAssertEqual(filtered["experience_level_filter"] as? String, "advanced")
        XCTAssertEqual(filtered["evidence_filter"] as? String, "self_reported")
    }

    func testBundledCitySearchSupportsRepresentativeCountriesAndRegions() async throws {
        let service = BundledLocationService()
        let cases = [
            (country: "US", region: "Florida", query: "", expectedCity: "Miami"),
            (country: "US", region: "Florida", query: "mi", expectedCity: "Miami"),
            (country: "US", region: "New Mexico", query: "alb", expectedCity: "Albuquerque"),
            (country: "US", region: "Puerto Rico", query: "pon", expectedCity: "Ponce"),
            (country: "US", region: "Florida", query: "cut", expectedCity: "Cutler Bay"),
            (country: "US", region: "Florida", query: "hom", expectedCity: "Homestead"),
            (country: "CA", region: "Ontario", query: "tor", expectedCity: "Toronto"),
            (country: "GB", region: "England", query: "lon", expectedCity: "London"),
            (country: "AU", region: "Victoria", query: "mel", expectedCity: "Melbourne"),
            (country: "IN", region: "Maharashtra", query: "mum", expectedCity: "Mumbai"),
            (country: "BD", region: "Dhaka Division", query: "dha", expectedCity: "Dhaka"),
            (country: "NZ", region: "Wellington Region", query: "wel", expectedCity: "Wellington"),
            (country: "IE", region: "Leinster", query: "dub", expectedCity: "Dublin"),
            (country: "PH", region: "National Capital Region", query: "man", expectedCity: "Manila"),
            (country: "AE", region: "Dubai", query: "dub", expectedCity: "Dubai"),
            (country: "BR", region: "São Paulo", query: "sao", expectedCity: "São Paulo"),
            (country: "MX", region: "Mexico City", query: "mex", expectedCity: "Mexico City"),
            (country: "DE", region: "State of Berlin", query: "ber", expectedCity: "Berlin"),
            (country: "PK", region: "Punjab", query: "lah", expectedCity: "Lahore"),
            (country: "ID", region: "Jakarta", query: "jak", expectedCity: "Jakarta"),
            (country: "SA", region: "Riyadh Region", query: "riy", expectedCity: "Riyadh"),
            (country: "ZA", region: "Gauteng", query: "joh", expectedCity: "Johannesburg")
        ]

        for testCase in cases {
            let results = try await service.searchCities(
                countryCode: testCase.country,
                region: testCase.region,
                query: testCase.query,
                limit: 20
            )

            XCTAssertLessThanOrEqual(results.count, 20)
            XCTAssertTrue(results.contains(where: { $0.city == testCase.expectedCity }))
            XCTAssertTrue(results.allSatisfy {
                $0.countryCode == testCase.country && $0.region == testCase.region
            })
        }
    }

    func testProfileLocationPrefersCanonicalCityAndRestrictsDirectoryOnlyMatches() throws {
        var profile = MockData.emptyProfile
        profile.city = "Montreal"
        profile.state = "Quebec"
        profile.countryCode = "CA"
        profile.cityID = UUID()
        let gym = Gym(id: UUID(), name: "Éconofitness", city: "Montréal", state: "Quebec", memberCount: 0, verifiedLiftCount: 0, countryCode: "CA")
        let canonical = LocationCitySuggestion(canonicalID: UUID(), city: "Montréal", region: "Quebec", countryCode: "CA", countryName: "Canada", population: nil)
        XCTAssertEqual(AppState.resolvedProfileCity(for: profile, suggestions: [canonical], gyms: [gym]), canonical)
        let locality = try XCTUnwrap(AppState.resolvedProfileCity(for: profile, suggestions: [], gyms: [gym]))
        XCTAssertEqual(locality.city, "Montréal")
        XCTAssertNil(locality.canonicalID)
        XCTAssertEqual(LaunchLocationCatalog.localGymOptionIDs([gym], profile: profile, noneID: "none"), ["none", gym.id.uuidString])
        profile.state = "Ontario"
        XCTAssertTrue(LaunchLocationCatalog.localGymOptionIDs([gym], profile: profile, noneID: "none").isEmpty)
        XCTAssertNil(AppState.resolvedProfileCity(for: profile, suggestions: [canonical], gyms: [gym]))
        profile.state = "Quebec"
        profile.countryCode = "US"
        XCTAssertNil(AppState.resolvedProfileCity(for: profile, suggestions: [canonical], gyms: [gym]))
    }

    func testBundledCitySearchDoesNotLeakAcrossRegions() async throws {
        let service = BundledLocationService()
        let results = try await service.searchCities(
            countryCode: "US",
            region: "Florida",
            query: "or",
            limit: 20
        )

        XCTAssertEqual(results.map(\.city), ["Orlando"])
    }

    func testPrivacyAudienceMatchesServerContract() throws {
        XCTAssertEqual(PrivacyAudience(rawValue: "public"), .publicProfile)
        XCTAssertEqual(PrivacyAudience(rawValue: "friends"), .friends)
        XCTAssertEqual(PrivacyAudience(rawValue: "gym"), .gym)
        XCTAssertEqual(PrivacyAudience(rawValue: "private"), .privateProfile)
        let defaults = ProfilePrivacySettings()
        XCTAssertEqual(defaults.profileAudience, .publicProfile)
        XCTAssertEqual(defaults.ageBandAudience, .publicProfile)
        XCTAssertEqual(defaults.bodyweightAudience, .publicProfile)
        XCTAssertEqual(defaults.locationAudience, .publicProfile)
        XCTAssertEqual(defaults.gymAudience, .publicProfile)
        XCTAssertTrue(defaults.showLiftVideos)
    }
    func testLiftVideoDurationPolicyAllowsThirtySecondsAndRejectsLongerClips() {
        XCTAssertTrue(LiftVideoPolicy.allows(duration: 30))
        XCTAssertFalse(LiftVideoPolicy.allows(duration: 30.001))
        XCTAssertFalse(LiftVideoPolicy.allows(duration: .infinity))
    }

    func testWorkoutVideoStorePersistsFileBackedPickerResult() async throws {
        let fileManager = FileManager.default
        let sourceURL = fileManager.temporaryDirectory
            .appendingPathComponent("picked-video-\(UUID().uuidString).mov")
        let contents = Data([0x01, 0x02, 0x03])
        try contents.write(to: sourceURL)
        var persistedURL: URL?
        defer {
            try? fileManager.removeItem(at: sourceURL)
            if let persistedURL { try? fileManager.removeItem(at: persistedURL) }
        }

        persistedURL = try await LocalWorkoutVideoStore().save(from: sourceURL, fileExtension: "mov")

        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(persistedURL)), contents)
        XCTAssertNotEqual(persistedURL, sourceURL)
        XCTAssertFalse(fileManager.fileExists(atPath: sourceURL.path))
    }

    func testProofVideoSizePolicyAllowsExactlyFiftyMBAndRejectsEmptyOrOversizeFiles() {
        let limit = 52_428_800
        XCTAssertNoThrow(try LiftVideoPolicy.validateFileSize(1))
        XCTAssertNoThrow(try LiftVideoPolicy.validateFileSize(limit))
        XCTAssertThrowsError(try LiftVideoPolicy.validateFileSize(0)) { error in
            XCTAssertEqual(error.localizedDescription, "That video is empty. Choose another video.")
        }
        XCTAssertThrowsError(try LiftVideoPolicy.validateFileSize(limit + 1)) { error in
            XCTAssertEqual(error.localizedDescription, "Videos must be 50 MB or smaller.")
        }
    }

    func testProofVideoUploadRejectsAnEmptyFileBeforeAuthentication() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://proof-video.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(storage: InMemorySupabaseAuthStorage(), autoRefreshToken: false))
        )
        let service = SupabaseMediaUploadService(client: client)

        do {
            _ = try await service.uploadLiftVideo(localURL: file, liftID: UUID(), ownerID: UUID()) { _ in
                XCTFail("The upload must not start for an empty file.")
            }
            XCTFail("An empty proof video must be rejected.")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .invalidInput("That video is empty. Choose another video."))
        }
    }

    func testLiftInsertKeepsTheInitiatingAccountAndRejectsAForeignReceipt() async throws {
        let repository = DemoRepository()
        let ownerID = repository.currentProfile.id
        let otherID = UUID()
        let store = CompetitionStore(repository: repository)
        let submission = try XCTUnwrap(store.makeSubmission(
            exercise: MockData.exercises[0], weight: 225, unit: .pounds, reps: 1,
            isActual: true, bodyweight: 200, date: .now, gymID: nil,
            equipment: .raw, visibility: .privateLift, videoURL: nil, caption: "",
            requestVerification: false
        ))
        let auth = InMemorySupabaseAuthStorage()
        let key = "proof-insert"
        let original = Session(
            accessToken: "offline-proof-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://proof-insert.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: auth, storageKey: key, autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        var other = original
        other.user.id = otherID
        other.accessToken = "offline-proof-other"
        let switched = try JSONEncoder().encode(other)
        let ownerSession = try JSONEncoder().encode(original)
        try auth.store(key: key, value: switched)
        let service = SupabaseLiftService(client: client) { request in
            try auth.store(key: key, value: switched)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-proof-owner")
            XCTAssertEqual(request.url?.lastPathComponent, "lift_submissions")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual((body["user_id"] as? String).flatMap(UUID.init(uuidString:)), ownerID)
            var receipt = body
            receipt["id"] = submission.id.uuidString
            receipt["user_id"] = otherID.uuidString
            receipt["created_at"] = "2026-12-01T12:00:00Z"
            receipt["updated_at"] = "2026-12-01T12:00:00Z"
            receipt["evidence_status"] = "self_reported"
            receipt["moderation_status"] = "clear"
            receipt["weight_per_hand"] = false
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 201,
                                                       httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: receipt), response)
        }
        do {
            _ = try await service.submit(submission)
            XCTFail("A different active account must not dispatch this insert.")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }

        try auth.store(key: key, value: ownerSession)
        do {
            _ = try await service.submit(submission)
            XCTFail("A receipt naming a different owner must not confirm the lift.")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .server("The saved lift could not be confirmed."))
        }
        let activeOwner = try await client.auth.session.user.id
        XCTAssertEqual(activeOwner, otherID)
    }

    func testProofUploadPinsStorageAndSameAssetFinalizationAcrossAccountSwitch() async throws {
        let ownerID = UUID()
        let otherID = UUID()
        let liftID = UUID()
        let auth = InMemorySupabaseAuthStorage()
        let key = "proof-attach"
        let original = Session(
            accessToken: "offline-proof-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        var other = original
        other.user.id = otherID
        other.accessToken = "offline-proof-other"
        let switched = try JSONEncoder().encode(other)
        try auth.store(key: key, value: JSONEncoder().encode(original))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://proof-attach.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: auth, storageKey: key, autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let forum = MockForumService(repository: DemoRepository())
        let posts = try await forum.posts(communityID: nil, limit: 20, offset: 0)
        let video = try XCTUnwrap(posts.first { $0.title == "Video test · App recording" }?.attachments.first)
        let file = try await forum.mediaURL(for: video)
        let wire = ProofFinalizationRequestCapture(ownerID: ownerID, liftID: liftID)
        let service = SupabaseMediaUploadService(
            client: client,
            fetch: { try await wire.finalize($0) },
            storageSession: StorageHTTPSession(
                fetch: { request in
                    // Switch accounts while the upload is in flight, before the finalizer dispatches.
                    try auth.store(key: key, value: switched)
                    return try await wire.upload(request)
                },
                upload: { _, _ in throw LiftRankServiceError.configurationMissing }
            )
        )
        let asset = try await service.uploadLiftVideo(localURL: file, liftID: liftID, ownerID: ownerID) { _ in }
        XCTAssertEqual(asset.ownerID, ownerID)
        let activeOwner = try await client.auth.session.user.id
        XCTAssertEqual(activeOwner, otherID)
        let requests = await wire.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer offline-proof-owner"
        })
        guard requests.count == 3 else { return }
        XCTAssertTrue(requests[0].url?.path.hasSuffix("/lift-videos/\(asset.storagePath)") == true)
        XCTAssertEqual(requests[1].httpBody, requests[2].httpBody)
        XCTAssertTrue(asset.storagePath.hasPrefix("\(ownerID.uuidString.lowercased())/\(liftID.uuidString.lowercased())/"))

        do {
            _ = try await service.uploadLiftVideo(localURL: file, liftID: liftID, ownerID: ownerID) { _ in }
            XCTFail("The next account cannot upload to the first owner's lift.")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }
        let requestsAfterWrongOwner = await wire.requests
        XCTAssertEqual(requestsAfterWrongOwner.count, 3)
    }

    func testProfileThumbnailLoadsFromDiskWithoutRenderPathIO() async throws {
        let userID = UUID()
        let store = LocalProfilePhotoStore.shared
        let image = try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill"))
        let avatarPath = try await store.save(image: image, userID: userID, mode: .demo)

        store.clearMemoryCache()
        XCTAssertNil(store.cachedThumbnail(for: avatarPath))

        let loaded = await store.loadThumbnail(for: avatarPath)

        XCTAssertNotNil(loaded)
        XCTAssertNotNil(store.cachedThumbnail(for: avatarPath))
        store.remove(avatarPath: avatarPath)
    }

    func testProductionConfigurationRejectsServiceRoleKey() {
        let serviceRoleKey = "eyJhbGciOiJub25lIn0.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.signature"
        let environment = [
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_SUPABASE_ANON_KEY": serviceRoleKey,
            "LIFTRANK_BACKEND_ENVIRONMENT": "production"
        ]

        XCTAssertNil(SupabaseConfiguration.load(environment: environment))
    }

    func testProductionConfigurationAcceptsAnonKey() {
        let anonKey = "eyJhbGciOiJub25lIn0.eyJyb2xlIjoiYW5vbiJ9.signature"
        let environment = [
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_SUPABASE_ANON_KEY": anonKey,
            "LIFTRANK_BACKEND_ENVIRONMENT": "production"
        ]

        XCTAssertNotNil(SupabaseConfiguration.load(environment: environment))
    }

    func testHostedConfigurationAcceptsPublishableKeyAndRejectsSecretKey() throws {
        var environment = [
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_BACKEND_ENVIRONMENT": "production"
        ]
        environment["LIFTRANK_SUPABASE_ANON_KEY"] = "sb_publishable_test-key"
        let publishable = try XCTUnwrap(SupabaseConfiguration.load(environment: environment))
        XCTAssertEqual(publishable.publicKey, "sb_publishable_test-key")

        environment["LIFTRANK_SUPABASE_ANON_KEY"] = "sb_secret_test-key"
        XCTAssertNil(SupabaseConfiguration.load(environment: environment))
        environment["LIFTRANK_SUPABASE_ANON_KEY"] = "not-a-publishable-key"
        XCTAssertNil(SupabaseConfiguration.load(environment: environment))
    }


    func testFocusedLaunchSourceDoesNotContainGymRankPlaceholders() {
        XCTAssertEqual(CanonicalRankingPresentation.text(rank: nil), "—")
        XCTAssertEqual(CanonicalRankingPresentation.text(rank: 12), "#12")
        XCTAssertFalse(CanonicalRankingPresentation.text(rank: nil).contains("Gym #"))
    }

    func testLeaderboardCurrentUserBadgeDoesNotUseDemoIdentity() {
        let activeProfileID = UUID()

        XCTAssertTrue(LeaderboardIdentityPresentation.isCurrentUser(
            entryProfileID: activeProfileID,
            activeProfileID: activeProfileID
        ))
        XCTAssertFalse(LeaderboardIdentityPresentation.isCurrentUser(
            entryProfileID: MockData.demoUserID,
            activeProfileID: activeProfileID
        ))
    }



    func testAuthenticatedProfilePhotoDownloadsIntoLocalCache() async throws {
        let repository = DemoRepository()
        let userID = repository.currentProfile.id
        let avatarPath = "test/\(userID.uuidString.lowercased())/avatar"
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
        let imageData = try XCTUnwrap(
            UIImage(systemName: "person.crop.circle.fill")?
                .withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
                .pngData()
        )
        let session = AccountSession(
            userID: userID,
            email: "avatar@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "avatar_lifter",
            displayName: "Avatar Lifter",
            bio: "",
            avatarPath: avatarPath,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        service.avatarDownload = ProfileAvatarDownload(fullImageData: imageData, thumbnailData: imageData)
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))

        await appState.signIn(email: "avatar@example.test", password: "password")

        // Avatar caching is intentionally deferred so it cannot hold up sign-in.
        for _ in 0..<200 {
            if LocalProfilePhotoStore.shared.thumbnail(for: avatarPath) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(service.downloadedAvatarPaths, [avatarPath])
        XCTAssertNotNil(LocalProfilePhotoStore.shared.thumbnail(for: avatarPath))
        await appState.cacheAuthenticatedProfilePhotoIfNeeded()
        XCTAssertEqual(service.downloadedAvatarPaths, [avatarPath])
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
    }

    func testAuthenticatedProfilePhotoDownloadDoesNotCacheAChangedAccount() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let avatarPath = "download-race/\(userID.uuidString.lowercased())/avatar"
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
        let session = AccountSession(userID: userID, email: "avatar-download-race@example.test", expiresAt: .now.addingTimeInterval(3_600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "avatar_download_race", displayName: "Avatar Download Race", bio: "",
            avatarPath: avatarPath, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: "US",
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session), profile: service,
            gyms: MockGymService(repository: repository), gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(), legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "avatar-download-race@example.test", password: "password")
        service.avatarDownload = ProfileAvatarDownload(fullImageData: try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill")?.pngData()), thumbnailData: nil)
        service.holdAvatarDownload = true
        let download = Task { await appState.cacheAuthenticatedProfilePhotoIfNeeded() }

        for _ in 0..<20 where !service.avatarDownloadStarted {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        repository.currentProfile.id = UUID()
        service.releaseAvatarDownload()
        await download.value

        XCTAssertNil(LocalProfilePhotoStore.shared.thumbnail(for: avatarPath))
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
    }

    func testUploadedProfilePhotoCachesReturnedServerAvatarPath() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let serverAvatarPath = "server/\(userID.uuidString.lowercased())/avatar"
        LocalProfilePhotoStore.shared.remove(avatarPath: serverAvatarPath)
        let session = AccountSession(
            userID: userID,
            email: "avatar-cache@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "avatar_cache_lifter",
            displayName: "Avatar Cache Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        service.uploadedAvatarReturnPath = serverAvatarPath
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "avatar-cache@example.test", password: "password")
        let image = try XCTUnwrap(
            UIImage(systemName: "person.crop.circle.fill")?
                .withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
        )

        try await appState.saveProfilePhoto(image)
        for _ in 0..<120 where appState.currentProfile.avatarPath != serverAvatarPath {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(appState.currentProfile.avatarPath, serverAvatarPath)
        XCTAssertNotNil(LocalProfilePhotoStore.shared.thumbnail(for: serverAvatarPath))
        LocalProfilePhotoStore.shared.remove(avatarPath: serverAvatarPath)
    }

    func testProfileEditDoesNotContinueAvatarUploadAfterAccountChange() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let session = AccountSession(
            userID: userID,
            email: "avatar-edit-race@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "avatar_edit_race",
            displayName: "Avatar Edit Race",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        service.holdAvatarUpload = true
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "avatar-edit-race@example.test", password: "password")

        let image = try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill"))
        let avatarPath = try await LocalProfilePhotoStore.shared.save(
            image: image,
            userID: userID,
            mode: .authenticated
        )
        var editedProfile = appState.currentProfile
        editedProfile.avatarPath = avatarPath
        let save = Task {
            await appState.saveEditedProfile(
                editedProfile,
                primaryGym: nil,
                privacy: appState.authenticatedPrivacy
            )
        }

        for _ in 0..<20 where !service.avatarUploadStarted {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        repository.currentProfile.id = UUID()
        service.releaseAvatarUpload()

        let didSave = await save.value
        XCTAssertFalse(didSave)
        XCTAssertEqual(service.saveProfileCount, 0)
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
    }

    func testProfileEditDoesNotSaveAProfileAfterAccountChangeWithoutAvatarUpload() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let session = AccountSession(
            userID: userID,
            email: "profile-edit-race@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "profile_edit_race",
            displayName: "Profile Edit Race",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "profile-edit-race@example.test", password: "password")
        service.holdAuthenticatedProfile = true

        var editedProfile = appState.currentProfile
        editedProfile.displayName = "Should Not Save"
        let save = Task {
            await appState.saveEditedProfile(
                editedProfile,
                primaryGym: nil,
                privacy: appState.authenticatedPrivacy
            )
        }

        while !service.authenticatedProfileStarted {
            await Task.yield()
        }
        repository.currentProfile.id = UUID()
        service.releaseAuthenticatedProfile()

        let didSave = await save.value
        XCTAssertFalse(didSave)
        XCTAssertEqual(service.saveProfileCount, 0)
    }

    func testRemovingProfilePhotoWinsOverAnInFlightUpload() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "avatar-race@example.test", expiresAt: .now.addingTimeInterval(3_600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "avatar_race_lifter", displayName: "Avatar Race Lifter", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: "US",
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        service.holdAvatarUpload = true
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session), profile: service,
            gyms: MockGymService(repository: repository), gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(), legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "avatar-race@example.test", password: "password")
        let image = try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill"))

        let upload = Task { await appState.saveProfilePhoto(image) }
        for _ in 0..<20 where !service.avatarUploadStarted {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        appState.removeProfilePhoto()
        XCTAssertTrue(service.avatarUploadStarted)
        service.releaseAvatarUpload()
        let saved = await upload.value
        XCTAssertFalse(saved, "A superseded photo upload should fail")
        for _ in 0..<20 where service.updateProfileCount < 1 {
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertNil(appState.currentProfile.avatarPath)
        XCTAssertNil(service.profile.avatarPath)
    }

    func testProfilePhotoUploadDoesNotUpdateAChangedAccount() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "avatar-account-race@example.test", expiresAt: .now.addingTimeInterval(3_600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "avatar_account_race", displayName: "Avatar Account Race", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: "US",
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        service.holdAvatarUpload = true
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session), profile: service,
            gyms: MockGymService(repository: repository), gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(), legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))
        await appState.signIn(email: "avatar-account-race@example.test", password: "password")
        let image = try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill"))

        let upload = Task { await appState.saveProfilePhoto(image) }
        for _ in 0..<20 where !service.avatarUploadStarted {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        repository.currentProfile.id = UUID()
        XCTAssertTrue(service.avatarUploadStarted)
        service.releaseAvatarUpload()
        let saved = await upload.value
        XCTAssertFalse(saved, "A superseded photo upload should fail")
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(service.updateProfileCount, 0)
    }

    @MainActor
    func testSigningIntoDifferentAccountClearsCachedWorkoutState() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let previousUserID = repository.currentProfile.id
        repository.completedWorkouts = [CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Previous account workout", dayLabel: "Monday", startedAt: .now,
            completedAt: .now, duration: 1_800, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )]
        repository.strainEntries = [StrainEntry(strain: 7)]
        repository.injuryEntries = [InjuryEntry(area: "Shoulder", description: "Old", intensity: 4)]
        repository.workoutPreferences.automaticallySubmitVideoBackedPRs = true
        let newUserID = UUID()
        let session = AccountSession(
            userID: newUserID, email: "new-account@example.test", expiresAt: .now.addingTimeInterval(3_600)
        )
        let profileService = TestProfileService(profile: AuthenticatedProfile(
            id: newUserID, username: "new_account", displayName: "New Account", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: "US",
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: profileService,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: newUserID)
        ))

        await appState.signIn(email: "new-account@example.test", password: "password")

        XCTAssertNotEqual(previousUserID, repository.currentProfile.id)
        XCTAssertEqual(repository.currentProfile.id, newUserID)
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertNil(repository.activeWorkout)
        XCTAssertTrue(repository.pendingCompletedWorkoutUploads.isEmpty)
        XCTAssertTrue(repository.strainEntries.isEmpty)
        XCTAssertTrue(repository.injuryEntries.isEmpty)
        XCTAssertFalse(repository.workoutPreferences.automaticallySubmitVideoBackedPRs)
    }


#if DEBUG
#endif




    func testGymOvertakeAndFriendNotificationDestinationsDecodeAndRoute() throws {
        let gymID = UUID()
        let payload: [String: Any] = ["kind": "leaderboard", "gymID": gymID.uuidString,
            "exerciseID": "barbell_bench_press", "rankingType": "Absolute",
            "ageGroup": "35–44", "sexCategory": "Male", "videoBackedOnly": true]
        let destination = try JSONDecoder().decode(NotificationDestination.self,
            from: JSONSerialization.data(withJSONObject: payload))
        let store = NotificationStore(repository: DemoRepository())
        guard case .leaderboard(let filters) = store.route(for: destination) else {
            return XCTFail("Expected gym ranking")
        }
        XCTAssertEqual(filters.gymID, gymID)
        XCTAssertEqual(filters.ageGroup, "35–44")
        XCTAssertEqual(filters.sexCategory, .male)
        XCTAssertEqual(filters.verificationLevel, .videoVerified)
        XCTAssertEqual(filters.rankingType, .absolute)
        XCTAssertEqual(filters.exerciseID, "barbell_bench_press")
        let friendDestination = try JSONDecoder().decode(NotificationDestination.self,
            from: Data(#"{"kind":"friendRequests"}"#.utf8))
        XCTAssertEqual(store.route(for: friendDestination), .friendRequests)
    }

    func testComparisonGroupsUseCatalogAccessoriesAndSeparateMainMovements() {
        let catalogIDs = Set(MockData.trainingExerciseLibrary.map(\.id))
        for group in LiftComparisonGroup.allCases {
            XCTAssertEqual(group.suggestedAccessories.count, Set(group.suggestedAccessories).count)
            XCTAssertTrue(Set(group.suggestedAccessories).isSubset(of: catalogIDs), group.title)
        }
        XCTAssertEqual(LiftComparisonGroup.deadlift.movements, [.conventionalDeadlift, .sumoDeadlift])
        XCTAssertFalse(LiftComparisonGroup.bench.movements.contains(.dumbbellBenchPress))
        XCTAssertFalse(LiftComparisonGroup.deadlift.movements.contains(.bentOverBarbellRow))
    }

    func testRivalComparisonMatchesSetupsAndUsesCanonicalWeight() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let ownID = UUID()
        let rivalID = UUID()
        var own = try XCTUnwrap(repository.lifts.first)
        own.id = UUID()
        own.userID = ownID
        own.exerciseID = "bench"
        own.visibility = .publicLift
        own.moderationStatus = .clear
        own.unit = .pounds
        own.weight = RankingCalculator.kilogramsToPounds(100)
        own.normalizedWeightKilograms = 100
        own.repetitions = 6
        own.variation = " Standard "
        own.weightPerHand = false
        var rival = own
        rival.id = UUID()
        rival.userID = rivalID
        rival.unit = .kilograms
        rival.weight = 125
        rival.normalizedWeightKilograms = 125
        rival.repetitions = 1
        rival.variation = "standard"
        var olderOwn = own
        olderOwn.id = UUID()
        olderOwn.normalizedWeightKilograms = 80
        let row = try XCTUnwrap(RankingCalculator.rivalLiftComparisons(
            ownID: ownID, rivalID: rivalID, lifts: [olderOwn, own, rival]).first)
        XCTAssertEqual(row.ownLift.id, own.id)
        XCTAssertEqual(RivalLiftComparison.oneRepMaxKilograms(row.ownLift), 120, accuracy: 0.001)
        XCTAssertEqual(row.differenceKilograms, -5, accuracy: 0.001)

        for change in [
            { (lift: inout LiftSubmission) in lift.visibility = .privateLift },
            { $0.visibility = .friendsLift },
            { $0.moderationStatus = .underReview },
            { $0.repetitions = 11 },
            { $0.repetitions = 0 },
            { $0.normalizedWeightKilograms = .nan },
            { $0.normalizedWeightKilograms = .infinity },
            { $0.normalizedWeightKilograms = .greatestFiniteMagnitude; $0.repetitions = 10 },
            { $0.normalizedWeightKilograms = .greatestFiniteMagnitude; $0.repetitions = 1 },
            { $0.normalizedWeightKilograms = 0 },
            { $0.exerciseID = "squat" },
            { $0.equipmentType = own.equipmentType == .raw ? .equipped : .raw },
            { $0.variation = "Paused" },
            { $0.weightPerHand = true }
        ] {
            var excluded = rival
            change(&excluded)
            XCTAssertTrue(RankingCalculator.rivalLiftComparisons(
                ownID: ownID, rivalID: rivalID, lifts: [own, excluded]).isEmpty)
        }
        own.visibility = .privateLift
        XCTAssertTrue(RankingCalculator.rivalLiftComparisons(
            ownID: ownID, rivalID: rivalID, lifts: [own, rival]).isEmpty)
    }

    func testRivalComparisonMatchesKnownAliasesWithoutMergingSetups() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        var own = try XCTUnwrap(repository.lifts.first)
        own.userID = UUID()
        own.exerciseID = "bench"
        own.variation = "Standard"
        own.visibility = .publicLift
        own.moderationStatus = .clear
        own.weightPerHand = false
        var rival = own
        rival.id = UUID()
        rival.userID = UUID()
        rival.exerciseID = "barbell-bench-press"
        XCTAssertEqual(RankingCalculator.rivalLiftComparisons(
            ownID: own.userID, rivalID: rival.userID, lifts: [own, rival]).count, 1)

        own.exerciseID = "leg_press"
        rival.exerciseID = "leg_press"
        own.variation = "Plate-loaded"
        rival.variation = "Stack"
        XCTAssertTrue(RankingCalculator.rivalLiftComparisons(
            ownID: own.userID, rivalID: rival.userID, lifts: [own, rival]).isEmpty)

        own.exerciseID = "deadlift"
        rival.exerciseID = "sumo-deadlift"
        own.variation = "Standard"
        rival.variation = "Standard"
        XCTAssertTrue(RankingCalculator.rivalLiftComparisons(
            ownID: own.userID, rivalID: rival.userID, lifts: [own, rival]).isEmpty)
    }

    func testRivalComparisonBreaksEqualResultsByDateThenID() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        var own = try XCTUnwrap(repository.lifts.first)
        own.id = UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!
        own.userID = UUID()
        own.visibility = .publicLift
        own.moderationStatus = .clear
        var duplicate = own
        duplicate.id = UUID(uuidString: "A0000000-0000-0000-0000-000000000002")!
        var rival = own
        rival.id = UUID()
        rival.userID = UUID()
        for lifts in [[own, duplicate, rival], [rival, duplicate, own]] {
            XCTAssertEqual(RankingCalculator.rivalLiftComparisons(
                ownID: own.userID, rivalID: rival.userID, lifts: lifts).first?.ownLift.id, own.id)
        }
        duplicate.performedAt = own.performedAt.addingTimeInterval(60)
        XCTAssertEqual(RankingCalculator.rivalLiftComparisons(
            ownID: own.userID, rivalID: rival.userID, lifts: [own, duplicate, rival]).first?.ownLift.id, duplicate.id)
    }

    @MainActor
    func testCancelledPublicProfileRefreshDoesNotReportSessionExpired() async {
        let repository = DemoRepository()
        let store = CompetitionStore(repository: repository, liftService: MockLiftService(repository: repository))
        let originalLifts = repository.lifts
        let refresh = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await store.refreshProfileSubmissions(for: repository.currentProfile.id)
                XCTFail("A canceled refresh must not complete")
            } catch is CancellationError {
                // Cancellation is not a sign-in or training-data failure.
            } catch {
                XCTFail("Expected cancellation, got \(error)")
            }
        }
        await refresh.value
        XCTAssertEqual(repository.lifts, originalLifts)
    }

    func testLegacyWorkoutComparisonSharingRemainsIndependentAndPrivate() {
        let defaults = ProfilePrivacySettings()
        XCTAssertFalse(defaults.shareWorkoutComparisons ?? false)
        let baseline = ProfileSettingsSnapshot(preferredUnit: .pounds, trainingFocus: nil, privacy: defaults)
        var optedIn = defaults
        optedIn.shareWorkoutComparisons = true
        let update = ProfileSettingsSnapshot(preferredUnit: .pounds, trainingFocus: nil, privacy: optedIn)
        XCTAssertEqual(update.changes(from: baseline), ["share_workout_comparisons": "true"])
        XCTAssertEqual(optedIn.workoutStatsAudience, defaults.workoutStatsAudience)
        XCTAssertEqual(optedIn.profileAudience, defaults.profileAudience)
    }

    func testRivalComparisonLoadsBothProfilesAndRejectsPrivateProfiles() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let store = CompetitionStore(repository: repository, liftService: MockLiftService(repository: repository))
        var rival = try XCTUnwrap(repository.profiles.first { $0.id != repository.currentProfile.id })
        rival.profileAudience = .publicProfile
        var matchingLift = try XCTUnwrap(repository.lifts.first { $0.userID == repository.currentProfile.id })
        matchingLift.id = UUID()
        matchingLift.userID = rival.id
        repository.lifts.append(matchingLift)
        let comparisons = try await store.compareLifts(with: rival)
        XCTAssertFalse(comparisons.comparisons.isEmpty)
        XCTAssertTrue(comparisons.comparisons.allSatisfy { $0.ownLift.userID == repository.currentProfile.id && $0.rivalLift.userID == rival.id })
        rival.profileAudience = .privateProfile
        let privateComparisons = try await store.compareLifts(with: rival)
        XCTAssertTrue(privateComparisons.comparisons.isEmpty)
        let selfComparisons = try await store.compareLifts(with: repository.currentProfile)
        XCTAssertTrue(selfComparisons.comparisons.isEmpty)
    }

    func testSuggestedRivalsCompareBestPublicLiftsAndRespectPrivacy() throws {
        let repository = DemoRepository()
        repository.seedDemoLeaderboardDataIfNeeded()
        let appState = AppState(repository: repository)
        var own = repository.currentProfile
        own.trainingFocus = nil
        own.ageGroup = "25–34"
        repository.currentProfile = own
        var close = own
        close.id = UUID()
        close.username = "close"
        close.hideExactAge = false
        var far = close
        far.id = UUID()
        far.username = "far"
        var privateProfile = close
        privateProfile.id = UUID()
        privateProfile.profileAudience = .privateProfile
        repository.profiles = [own, far, close, privateProfile]
        var base = try XCTUnwrap(repository.lifts.first)
        base.id = UUID()
        base.userID = own.id
        base.visibility = .publicLift
        base.moderationStatus = .clear
        base.normalizedWeightKilograms = 100
        var nearLift = base
        nearLift.id = UUID()
        nearLift.userID = close.id
        nearLift.normalizedWeightKilograms = 105
        var farLift = nearLift
        farLift.id = UUID()
        farLift.userID = far.id
        farLift.normalizedWeightKilograms = 160
        var oldFarLift = farLift
        oldFarLift.id = UUID()
        oldFarLift.normalizedWeightKilograms = 100
        repository.lifts = [base, nearLift, oldFarLift, farLift]

        let rivals = appState.suggestedTrainingRivals
        XCTAssertEqual(rivals.first?.profile.id, close.id)
        XCTAssertTrue(try XCTUnwrap(rivals.first).reason.contains("Similar"))
        XCTAssertFalse(rivals.contains { $0.profile.id == own.id || $0.profile.id == privateProfile.id })
        XCTAssertEqual(rivals.first { $0.profile.id == far.id }?.reason, "Same age group")

        nearLift.visibility = .privateLift
        close.hideExactAge = true
        repository.lifts = [base, nearLift]
        repository.profiles = [own, close]
        XCTAssertTrue(appState.suggestedTrainingRivals.isEmpty)
    }

    func testOpeningNotificationPreservesUnreadStateAndTypedLeaderboardRoute() throws {
        let repository = DemoRepository()
        let store = NotificationStore(repository: repository)
        let gymID = UUID()
        let notification = NotificationItem(
            id: UUID(),
            title: "Rank changed",
            message: "You moved up.",
            kind: "Ranking",
            createdAt: .now,
            isRead: false,
            destination: NotificationDestination(
                kind: .leaderboard,
                exerciseID: "deadlift",
                gymID: gymID,
                rankingType: .poundForPound
            )
        )
        store.replaceNotifications([notification])

        let item = try XCTUnwrap(store.currentNotification(id: notification.id, generation: store.readyGeneration))
        let route = store.route(for: item.destination)

        guard case .leaderboard(let filters) = route else {
            return XCTFail("Expected a typed leaderboard route")
        }
        XCTAssertEqual(filters.exerciseID, "deadlift")
        XCTAssertEqual(filters.gymID, gymID)
        XCTAssertEqual(filters.rankingType, .poundForPound)
        XCTAssertEqual(store.unreadCount, 1)
        XCTAssertFalse(try XCTUnwrap(store.notifications.first).isRead)
    }

    func testForumReplyNotificationRoutesToExactPost() throws {
        let repository = DemoRepository()
        let store = NotificationStore(repository: repository)
        let postID = UUID()
        let notification = NotificationItem(
            id: UUID(), title: "New reply", message: "A lifter replied.", kind: "forum_reply",
            createdAt: .now, isRead: false,
            destination: NotificationDestination(kind: .forumPost, targetID: postID)
        )

        let route = store.route(for: notification.destination)

        guard case .forumPost(let routedPostID, let routedCommentID) = route else {
            return XCTFail("Expected a forum-post route")
        }
        XCTAssertEqual(routedPostID, postID)
        XCTAssertNil(routedCommentID)
    }

    func testForumModelsRepresentAuthorsRemovedByAccountDeletion() {
        let post = ForumPost(
            id: UUID(), communityID: UUID(), gymID: nil, authorID: nil,
            kind: "Discussion", title: "Retained", body: "Post body", tag: nil,
            liftID: nil, isPinned: false, isLocked: false, createdAt: .now
        )
        let comment = ForumComment(
            id: UUID(), postID: post.id, authorID: nil, parentCommentID: nil,
            body: "Retained comment", createdAt: .now
        )

        XCTAssertNil(post.authorID)
        XCTAssertNil(comment.authorID)
        XCTAssertEqual(post.body, "Post body")
        XCTAssertEqual(comment.body, "Retained comment")
    }

    func testForumReplyNotificationCarriesExactCommentTarget() throws {
        let repository = DemoRepository()
        let store = NotificationStore(repository: repository)
        let postID = UUID()
        let commentID = UUID()
        let notification = NotificationItem(
            id: UUID(), title: "New reply", message: "A lifter replied.", kind: "forum_reply",
            createdAt: .now, isRead: false,
            destination: NotificationDestination(kind: .forumPost, targetID: postID, commentID: commentID)
        )

        let route = store.route(for: notification.destination)

        guard case .forumPost(let routedPostID, let routedCommentID) = route else {
            return XCTFail("Expected a forum-post route")
        }
        XCTAssertEqual(routedPostID, postID)
        XCTAssertEqual(routedCommentID, commentID)
    }

    func testWatchingShowsOnlyCurrentWatchesAndPreservesReplies() async throws {
        let repo = DemoRepository()
        let store = ForumStore(service: MockForumService(repository: repo))
        let viewer = repo.currentProfile.id
        let groups = try await store.directory(viewerID: viewer).communities
        let group = try XCTUnwrap(groups.first)
        let status = try await store.setMembership(communityID: group.id, joined: true, viewerID: viewer)
        XCTAssertEqual(status, "Joined")
        let post = try await store.createPost(ForumPostDraft(
            communityID: group.id, kind: "Discussion", title: "Weekend lifting club", body: "Who is training?",
            tag: nil, liftID: nil
        ))
        try await store.watch(postID: post.id, watched: true)
        let reply = try await store.createComment(postID: post.id, body: "Saturday", parentCommentID: nil)
        let watched = try await store.watchedPosts(limit: 50, offset: 0, viewerID: viewer)
        XCTAssertEqual(watched.map(\.id), [post.id])
        let reopened = try await store.thread(postID: post.id, viewerID: viewer)
        XCTAssertEqual(reopened?.isWatching, true)
        XCTAssertEqual(reopened?.comments.first?.id, reply.id)
        try await store.watch(postID: post.id, watched: false)
        let remaining = try await store.watchedPosts(limit: 50, offset: 0, viewerID: viewer)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testForumStoreVoteToggleTracksDirectionAndRejectsInvalidAction() async throws {
        let service = MockForumService(repository: DemoRepository())
        let store = ForumStore(service: service)
        let post = try await store.createPost(ForumPostDraft(
            communityID: UUID(), kind: "Discussion", title: "Vote test", body: "Body",
            tag: nil, liftID: nil
        ))

        let upvoted = try await store.toggleVote(on: post, direction: 1)
        XCTAssertEqual(upvoted.voteCount, 1)
        XCTAssertEqual(upvoted.currentUserVote, 1)

        let switched = try await store.toggleVote(on: upvoted, direction: -1)
        XCTAssertEqual(switched.voteCount, -1)
        XCTAssertEqual(switched.currentUserVote, -1)

        let cleared = try await store.toggleVote(on: switched, direction: -1)
        XCTAssertEqual(cleared.voteCount, 0)
        XCTAssertNil(cleared.currentUserVote)

        do {
            _ = try await store.toggleVote(on: cleared, direction: 0)
            XCTFail("An unsupported vote direction should be rejected")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .invalidInput("Choose an upvote or downvote."))
        }
    }

    func testForumDemoMediaFixturesResolveAndPhotoPreparationNormalizesToJPEG() async throws {
        let service = MockForumService(repository: DemoRepository())
        let posts = try await service.posts(communityID: nil, limit: 20, offset: 0)
        let photo = try XCTUnwrap(posts.first { $0.title == "Photo test · Lift Rivals" }?.attachments.first)
        let video = try XCTUnwrap(posts.first { $0.title == "Video test · App recording" }?.attachments.first)
        XCTAssertEqual(photo.kind.rawValue, ForumAttachment.Kind.photo.rawValue)
        XCTAssertEqual(video.kind.rawValue, ForumAttachment.Kind.video.rawValue)

        let photoURL = try await service.mediaURL(for: photo)
        let videoURL = try await service.mediaURL(for: video)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photoURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
        XCTAssertEqual(videoURL.pathExtension.lowercased(), "mp4")
        let videoAsset = AVURLAsset(url: videoURL)
        let videoDuration = videoAsset.duration.seconds
        let audioTracks = videoAsset.tracks(withMediaType: AVMediaType.audio)
        XCTAssertEqual(videoDuration, 6, accuracy: 0.1)
        XCTAssertEqual(audioTracks.count, 0)

        let preparedPhoto = try await ForumMediaPreparation.prepare(photoURL, kind: .photo)
        defer { try? FileManager.default.removeItem(at: preparedPhoto.fileURL) }
        XCTAssertEqual(preparedPhoto.fileURL.pathExtension, "jpg")
        XCTAssertEqual(preparedPhoto.contentType, "image/jpeg")
        let preparedSize = try preparedPhoto.fileURL.resourceValues(forKeys: Set<URLResourceKey>([.fileSizeKey])).fileSize ?? 0
        XCTAssertGreaterThan(preparedSize, 0)
        XCTAssertLessThanOrEqual(preparedSize, 10 * 1_024 * 1_024)
        XCTAssertNotNil(UIImage(contentsOfFile: preparedPhoto.fileURL.path))
    }

    func testForumMediaPostRetryEditAndDeletePreserveAndCleanUpTheUpload() async throws {
        let service = MockForumService(repository: DemoRepository())
        let seedPosts = try await service.posts(communityID: nil, limit: 20, offset: 0)
        let photo = try XCTUnwrap(seedPosts.first { $0.title == "Photo test · Lift Rivals" }?.attachments.first)
        let sourceURL = try await service.mediaURL(for: photo)
        let prepared = try await ForumMediaPreparation.prepare(sourceURL, kind: .photo)
        defer { try? FileManager.default.removeItem(at: prepared.fileURL) }

        let postID = UUID()
        let draft = ForumPostDraft(
            id: postID, communityID: try XCTUnwrap(seedPosts.first?.communityID), kind: "Discussion",
            title: "Media retry test", body: "Photo attachment", tag: nil, liftID: nil, media: prepared
        )
        let created = try await service.createPost(draft)
        let attachment = try XCTUnwrap(created.attachments.first)
        XCTAssertEqual(attachment.kind.rawValue, ForumAttachment.Kind.photo.rawValue)
        let uploadedURL = try await service.mediaURL(for: attachment)
        defer { try? FileManager.default.removeItem(at: uploadedURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: uploadedURL.path))

        try FileManager.default.removeItem(at: prepared.fileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.fileURL.path))
        let retried = try await service.createPost(draft)
        XCTAssertEqual(retried.id, postID)
        XCTAssertEqual(retried.attachments, created.attachments)
        let afterRetry = try await service.posts(communityID: draft.communityID, limit: 20, offset: 0)
        let matchingPosts = afterRetry.filter { $0.id == postID }
        XCTAssertEqual(matchingPosts.count, 1)

        let edited = try await service.updatePost(postID: postID, title: "Edited media post", body: "Text changed")
        XCTAssertEqual(edited.attachments, created.attachments)
        XCTAssertTrue(FileManager.default.fileExists(atPath: uploadedURL.path))

        try await service.deletePost(postID: postID)
        let deletedThread = try await service.thread(postID: postID)
        XCTAssertNil(deletedThread)
        XCTAssertFalse(FileManager.default.fileExists(atPath: uploadedURL.path), "Deleting the post should remove its demo media copy")
    }

    func testForumPhotoPreparationRejectsAnUnreadableImage() async throws {
        let unreadable = FileManager.default.temporaryDirectory.appendingPathComponent("forum-invalid-photo-\(UUID().uuidString).txt")
        try Data("not an image".utf8).write(to: unreadable)
        defer { try? FileManager.default.removeItem(at: unreadable) }

        do {
            _ = try await ForumMediaPreparation.prepare(unreadable, kind: .photo)
            XCTFail("An unreadable photo should be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("photo could not be opened"))
        }
    }

    func testForumVideoPreparationAndPostKeepPlayableUploadedMedia() async throws {
        let service = MockForumService(repository: DemoRepository())
        let seedPosts = try await service.posts(communityID: nil, limit: 20, offset: 0)
        let videoPost = try XCTUnwrap(seedPosts.first { $0.title == "Video test · App recording" })
        let video = try XCTUnwrap(videoPost.attachments.first)
        let sourceURL = try await service.mediaURL(for: video)
        let prepared = try await ForumMediaPreparation.prepare(sourceURL, kind: .video)
        defer { try? FileManager.default.removeItem(at: prepared.fileURL) }
        XCTAssertEqual(prepared.fileURL.pathExtension.lowercased(), "mp4")
        XCTAssertEqual(prepared.contentType, "video/mp4")

        let sourceAsset = AVURLAsset(url: prepared.fileURL)
        let duration = try await sourceAsset.load(.duration).seconds
        let tracks = try await sourceAsset.loadTracks(withMediaType: .video)
        XCTAssertGreaterThan(duration, 0)
        XCTAssertFalse(tracks.isEmpty)

        let draft = ForumPostDraft(
            id: UUID(), communityID: try XCTUnwrap(videoPost.communityID), kind: "Discussion",
            title: "Video attachment test", body: "Playable video", tag: nil, liftID: nil, media: prepared
        )
        let created = try await service.createPost(draft)
        let attachment = try XCTUnwrap(created.attachments.first)
        XCTAssertEqual(attachment.kind.rawValue, ForumAttachment.Kind.video.rawValue)
        let uploadedURL = try await service.mediaURL(for: attachment)
        defer { try? FileManager.default.removeItem(at: uploadedURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: uploadedURL.path))

        try FileManager.default.removeItem(at: prepared.fileURL)
        let uploadedAsset = AVURLAsset(url: uploadedURL)
        let uploadedDuration = try await uploadedAsset.load(.duration).seconds
        let uploadedTracks = try await uploadedAsset.loadTracks(withMediaType: .video)
        let playable = try await uploadedAsset.load(.isPlayable)
        XCTAssertEqual(uploadedDuration, duration, accuracy: 0.1)
        XCTAssertFalse(uploadedTracks.isEmpty)
        XCTAssertTrue(playable)
        let generator = AVAssetImageGenerator(asset: uploadedAsset)
        generator.maximumSize = CGSize(width: 320, height: 320)
        let frame = try await generator.image(at: CMTime(seconds: uploadedDuration / 2, preferredTimescale: 600))
        XCTAssertGreaterThan(frame.image.width, 0)
        XCTAssertGreaterThan(frame.image.height, 0)
        try await service.deletePost(postID: created.id)
    }

    func testUnknownNotificationDestinationFallsBackWithoutDroppingTheNotification() throws {
        let data = #"{"kind":"forumComment","targetID":"00000000-0000-0000-0000-000000000001"}"#.data(using: .utf8)!
        let destination = try JSONDecoder().decode(NotificationDestination.self, from: data)

        XCTAssertEqual(destination.kind, .unsupported)
        XCTAssertEqual(destination.targetID, UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    }

    func testRemoteNotificationPayloadDecodesRecipientAndRoutesTypedDestination() throws {
        let recipientID = UUID()
        let postID = UUID()
        let commentID = UUID()
        let userInfo: [String: Any] = [
            "recipient_id": recipientID.uuidString,
            "destination": [
                "kind": "forumPost",
                "targetID": postID.uuidString,
                "commentID": commentID.uuidString
            ] as [String: Any]
        ]
        let destinationData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(userInfo["destination"]))
        let destination = try JSONDecoder().decode(NotificationDestination.self, from: destinationData)
        let decodedRecipientID = (userInfo["recipient_id"] as? String).flatMap(UUID.init(uuidString:))

        XCTAssertEqual(decodedRecipientID, recipientID)
        XCTAssertEqual(destination.kind, .forumPost)

        let store = NotificationStore(repository: DemoRepository())
        guard case .forumPost(let routedPostID, let routedCommentID) = store.route(for: destination) else {
            return XCTFail("Expected a typed forum-post route from the push payload")
        }
        XCTAssertEqual(routedPostID, postID)
        XCTAssertEqual(routedCommentID, commentID)
    }

    @MainActor
    func testLiftNotificationRoutesToTheCurrentProfileInsteadOfLiftID() throws {
        let repository = DemoRepository()
        let store = NotificationStore(repository: repository)
        let notification = NotificationItem(
            id: UUID(), title: "Lift approved", message: "Your lift was approved.", kind: "Approved",
            createdAt: .now, isRead: false,
            destination: NotificationDestination(kind: .lift, targetID: UUID())
        )
        store.replaceNotifications([notification])

        let route = store.route(for: notification.destination)

        guard case .profile(let profileID) = route else {
            return XCTFail("Expected lift notification to open a profile")
        }
        XCTAssertEqual(profileID, repository.currentProfile.id)
    }

    @MainActor
    func testExternalGymNotificationOpensAuthorizedGymWithoutAnInboxRow() async throws {
        let repository = DemoRepository()
        let gym = Gym(
            id: UUID(), name: "Downtown Strength", city: "Austin", state: "Texas",
            memberCount: 0, verifiedLiftCount: 0
        )
        let gymService = GatedGymService(gym: gym)
        let appState = notificationTestState(repository: repository, gyms: gymService)
        await appState.verifyRemotePresentation()
        while !appState.canPresentRemoteData { await Task.yield() }
        XCTAssertTrue(appState.canPresentRemoteData)
        XCTAssertTrue(appState.notifications.isEmpty)

        appState.openNotificationDestination(NotificationDestination(kind: .gym, gymID: gym.id))
        while !gymService.requestStarted { await Task.yield() }
        XCTAssertNil(appState.selectedGym)
        gymService.release()
        while appState.notificationDestinationLoading { await Task.yield() }

        XCTAssertEqual(appState.selectedGym?.id, gym.id)
        XCTAssertEqual(appState.selectedTab, 0)
    }

    func testNotificationCannotOpenGymAfterRowRemovalOrRetargetDuringLookup() async {
        for removeRow in [false, true] {
            let repository = DemoRepository()
            let gym = Gym(id: UUID(), name: "Gym test", city: "Austin", state: "Texas", memberCount: 0, verifiedLiftCount: 0)
            let gymService = GatedGymService(gym: gym)
            let app = notificationTestState(repository: repository, gyms: gymService)
            await app.verifyRemotePresentation()
            while !app.canPresentRemoteData { await Task.yield() }
            var notice = NotificationItem(id: UUID(), title: "Gym", message: "", kind: "Gym", createdAt: .now, isRead: false,
                                          destination: NotificationDestination(kind: .gym, gymID: gym.id))
            app.notificationStore.replaceNotifications([notice])
            app.selectedTab = AppTab.track.rawValue

            app.openNotification(id: notice.id, generation: app.notificationStore.readyGeneration)
            while !gymService.requestStarted { await Task.yield() }
            notice.destination = .home
            app.notificationStore.replaceNotifications(removeRow ? [] : [notice])
            gymService.release()
            while app.notificationDestinationLoading { await Task.yield() }

            XCTAssertNil(app.selectedGym)
            XCTAssertEqual(app.selectedTab, AppTab.track.rawValue)
            XCTAssertNil(app.notificationNavigationMessage)
            if !removeRow {
                app.openNotification(id: notice.id, generation: app.notificationStore.readyGeneration)
                XCTAssertEqual(app.selectedTab, AppTab.home.rawValue)
            }
        }
    }

    private func notificationTestState(repository: DemoRepository, gyms: any GymService,
                                       notifications: TestPushNotificationService? = nil,
                                       authentication: TestSessionAuthenticationService? = nil) -> AppState {
        let currentSession = AccountSession(userID: repository.currentProfile.id, email: nil, expiresAt: .now.addingTimeInterval(3_600))
        let authentication = authentication ?? TestSessionAuthenticationService(session: currentSession)
        let unavailable = UnavailableAccountDataService()
        let app = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: authentication, profile: unavailable, gyms: gyms, gymMemberships: unavailable,
            exercises: unavailable, notifications: notifications ?? TestPushNotificationService()
        ))
        app.sessionStore.updateSession(currentSession)
        app.sessionStore.transition(to: .authenticated)
        app.setRemotePresentationActive(true)
        return app
    }


    func testTrainingFocusSurvivesProfileSaveRefreshAndOlderCache() async throws {
        let repository = DemoRepository()
        let remoteRepository = DemoRepository()
        let service = MockProfileService(repository: remoteRepository)
        let store = ProfileStore(repository: repository, profileService: service)
        for focus in TrainingFocus.allCases {
            var edited = repository.currentProfile
            edited.trainingFocus = focus
            let saved = try await store.saveEditedProfile(
                edited, primaryGym: nil, privacy: ProfilePrivacySettings(), authenticated: true
            )
            XCTAssertEqual(saved.trainingFocus, focus)
            let refreshed = try await service.authenticatedProfile()
            XCTAssertEqual(SupabaseProfileMapper.authenticated(refreshed).trainingFocus, focus)
            var staleLocal = repository.currentProfile
            staleLocal.trainingFocus = nil
            store.saveProfile(staleLocal)
            store.applyAuthenticatedProfile(refreshed, retainingDemoProfiles: false)
            XCTAssertEqual(store.currentProfile.trainingFocus, focus)
        }
        let data = try JSONEncoder().encode(repository.currentProfile)
        var olderCache = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        olderCache.removeValue(forKey: "trainingFocus")
        let decoded = try JSONDecoder().decode(UserProfile.self, from: JSONSerialization.data(withJSONObject: olderCache))
        XCTAssertNil(decoded.trainingFocus)
        remoteRepository.currentProfile.trainingFocus = nil
        store.applyAuthenticatedProfile(try await service.authenticatedProfile(), retainingDemoProfiles: false)
        XCTAssertNil(store.currentProfile.trainingFocus)
    }

    func testLegacyPrivacySettingsDecodeWithPrivateWorkoutStatsDefault() throws {
        let legacy = Data(#"{"profileAudience":"friends","ageBandAudience":"public","divisionAudience":"friends","bodyweightAudience":"private","locationAudience":"private","gymAudience":"public","friendListAudience":"friends","showLiftVideos":false}"#.utf8)

        let privacy = try JSONDecoder().decode(ProfilePrivacySettings.self, from: legacy)

        XCTAssertEqual(privacy.profileAudience, .friends)
        XCTAssertEqual(privacy.bodyweightAudience, .privateProfile)
        XCTAssertEqual(privacy.locationAudience, .privateProfile)
        XCTAssertFalse(privacy.showLiftVideos)
        XCTAssertNil(privacy.workoutStatsAudience)
        XCTAssertEqual(privacy.workoutStatsAudience ?? .privateProfile, .privateProfile)
    }

    func testPublicWorkoutStatsRequireBothAudiencesWithoutChangingOtherSharing() {
        for profileAudience in PrivacyAudience.allCases {
            for statsAudience in PrivacyAudience.allCases.map(Optional.some) + [nil] {
                var privacy = ProfilePrivacySettings(
                    profileAudience: profileAudience,
                    showLiftVideos: false,
                    workoutStatsAudience: statsAudience,
                    shareWorkoutStartsWithFriends: true,
                    sharePRsWithFriends: true,
                    gymOvertakeAlerts: true
                )
                let expected = profileAudience == .publicProfile && statsAudience == .publicProfile
                XCTAssertEqual(privacy.sharesWorkoutStatsPublicly, expected)
                privacy.showLiftVideos = true
                privacy.shareWorkoutStartsWithFriends = false
                privacy.sharePRsWithFriends = false
                privacy.gymOvertakeAlerts = false
                XCTAssertEqual(privacy.sharesWorkoutStatsPublicly, expected,
                               "Video, activity, and alert choices must not change workout-stat visibility")
            }
        }
    }

    func testProfileSettingsSnapshotNormalizesDefaultsAndSendsOnlyChangedFields() throws {
        let legacyPrivacy = ProfilePrivacySettings()
        let normalizedPrivacy = ProfilePrivacySettings(
            workoutStatsAudience: .privateProfile,
            shareWorkoutStartsWithFriends: false,
            sharePRsWithFriends: false
        )
        let baseline = ProfileSettingsSnapshot(
            preferredUnit: .pounds,
            trainingFocus: .powerlifting,
            privacy: legacyPrivacy
        )
        let normalized = ProfileSettingsSnapshot(
            preferredUnit: .pounds,
            trainingFocus: .powerlifting,
            privacy: normalizedPrivacy
        )
        XCTAssertEqual(baseline, normalized)

        let changedPrivacy = ProfilePrivacySettings(
            profileAudience: .friends,
            workoutStatsAudience: .privateProfile,
            shareWorkoutStartsWithFriends: false,
            sharePRsWithFriends: false
        )
        let changed = ProfileSettingsSnapshot(
            preferredUnit: .kilograms,
            trainingFocus: nil,
            privacy: changedPrivacy
        )
        let changes = changed.changes(from: baseline)

        XCTAssertEqual(Set(changes.keys), ["preferred_unit", "training_focus", "profile_audience"])
        XCTAssertEqual(changes["preferred_unit"]!, "kg")
        XCTAssertNil(changes["training_focus"]!)
        XCTAssertEqual(changes["profile_audience"]!, "friends")

        let expectedChanges = baseline.fields.filter { changes.keys.contains($0.key) }
        let encoded = try JSONEncoder().encode(["changes": changes, "expected": expectedChanges])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: [String: Any]])
        XCTAssertTrue(payload["changes"]?["training_focus"] is NSNull)
        XCTAssertEqual(payload["expected"]?["training_focus"] as? String, TrainingFocus.powerlifting.rawValue)
    }

    @MainActor
    func testProfileStoreSavesAccountSettingsReadbackAndRejectsAccountSwitch() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let original = AuthenticatedProfile(
            id: userID,
            username: "settings_owner",
            displayName: "Settings Owner",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: nil,
            heightCentimeters: nil,
            bodyweightPounds: nil,
            city: nil,
            region: nil,
            countryCode: nil,
            yearsExperience: nil,
            experienceLevel: nil,
            privacy: ProfilePrivacySettings(),
            trainingFocus: .powerlifting
        )
        repository.currentProfile.id = userID
        let service = TestProfileService(profile: original)
        let store = ProfileStore(repository: repository, profileService: service)
        store.applyAuthenticatedProfile(original, retainingDemoProfiles: false)

        var readback = original
        readback.preferredUnit = .kilograms
        readback.trainingFocus = nil
        readback.privacy.profileAudience = .friends
        let expected = ProfileSettingsSnapshot(
            preferredUnit: original.preferredUnit,
            trainingFocus: original.trainingFocus,
            privacy: original.privacy
        )
        let requested = ProfileSettingsSnapshot(
            preferredUnit: .kilograms,
            trainingFocus: nil,
            privacy: readback.privacy
        )
        service.saveSettingsResponse = readback

        let saved = try await store.saveSettings(requested, expected: expected)
        XCTAssertEqual(saved, readback)
        XCTAssertEqual(store.currentProfile.id, userID)
        XCTAssertEqual(store.currentProfile.preferredUnit, .kilograms)
        XCTAssertNil(store.currentProfile.trainingFocus)
        XCTAssertEqual(store.currentProfile.profileAudience, .friends)
        XCTAssertEqual(service.settingsSaveRequests.count, 1)
        XCTAssertEqual(service.settingsSaveRequests.first?.settings, requested)
        XCTAssertEqual(service.settingsSaveRequests.first?.expected, expected)

        service.holdSettingsSave = true
        let secondRequest = ProfileSettingsSnapshot(
            preferredUnit: .pounds,
            trainingFocus: nil,
            privacy: readback.privacy
        )
        let saveTask = Task {
            try await store.saveSettings(secondRequest, expected: requested)
        }
        for _ in 0..<40 where !service.settingsSaveStarted {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(service.settingsSaveStarted)

        let otherUserID = UUID()
        var switchedProfile = store.currentProfile
        switchedProfile.id = otherUserID
        switchedProfile.username = "other_settings_user"
        repository.currentProfile = switchedProfile
        service.releaseSettingsSave()

        do {
            _ = try await saveTask.value
            XCTFail("A settings response for the previous account must be rejected")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .sessionExpired)
        }
        XCTAssertEqual(store.currentProfile.id, otherUserID)
        XCTAssertEqual(store.currentProfile.username, "other_settings_user")
        XCTAssertEqual(service.settingsSaveRequests.count, 2)
    }

    func testProfileStoreOwnsAuthenticatedMappingAndProductionIsolation() {
        let repository = DemoRepository()
        let store = ProfileStore(repository: repository)
        let userID = UUID()
        let remote = AuthenticatedProfile(
            id: userID,
            username: "production_lifter",
            displayName: "Production Lifter",
            bio: "",
            avatarPath: "avatars/production.jpg",
            onboardingCompleted: true,
            preferredUnit: .kilograms,
            birthDate: nil,
            sexCategory: .female,
            heightCentimeters: 170,
            city: "Austin",
            region: "Texas",
            countryCode: "US",
            yearsExperience: 4,
            experienceLevel: .intermediate,
            privacy: ProfilePrivacySettings(
                bodyweightAudience: .privateProfile,
                locationAudience: .privateProfile,
                gymAudience: .privateProfile,
                showLiftVideos: false
            )
        )

        store.applyAuthenticatedProfile(remote, retainingDemoProfiles: false)

        XCTAssertEqual(store.currentProfile.id, userID)
        XCTAssertEqual(store.currentProfile.username, "production_lifter")
        XCTAssertEqual(store.currentProfile.avatarPath, "avatars/production.jpg")
        XCTAssertEqual(store.currentProfile.heightInches, 170 / 2.54, accuracy: 0.001)
        XCTAssertTrue(store.currentProfile.hideBodyweight)
        XCTAssertTrue(store.currentProfile.hideCity)
        XCTAssertTrue(store.currentProfile.hideGym)
        XCTAssertTrue(store.currentProfile.hideLiftVideos)
        XCTAssertEqual(store.profiles.map(\.id), [userID])
    }

    func testProfileStoreTreatsRemoteAvatarRemovalAsAuthoritative() {
        let repository = DemoRepository()
        var local = repository.currentProfile
        local.avatarPath = "local-profile-photos/member-thumb.jpg"
        repository.currentProfile = local
        let store = ProfileStore(repository: repository)
        let userID = UUID()
        let remote = AuthenticatedProfile(
            id: userID,
            username: "production_lifter",
            displayName: "Production Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: 180,
            city: "Miami",
            region: "Florida",
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        )

        store.applyAuthenticatedProfile(remote, retainingDemoProfiles: false)

        XCTAssertNil(store.currentProfile.avatarPath)
    }

    func testProfileStorePreservesCachedProfilesWhenRefreshingSameAccount() {
        let repository = DemoRepository()
        let userID = UUID()
        var current = MockData.emptyProfile
        current.id = userID
        current.username = "current_lifter"
        let cachedProfile = MockData.demoProfile
        repository.currentProfile = current
        repository.profiles = [current, cachedProfile]
        let store = ProfileStore(repository: repository)
        let remote = AuthenticatedProfile(
            id: userID,
            username: "current_lifter",
            displayName: "Current Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        )

        store.applyAuthenticatedProfile(remote, retainingDemoProfiles: false)

        XCTAssertEqual(store.profiles.map(\.id), [userID, cachedProfile.id])
    }

    func testPendingAuthenticatedAvatarUploadRetriesDuringAccountLoad() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let avatarPath = "\(userID.uuidString.lowercased())/avatar"
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
        let image = try XCTUnwrap(UIImage(systemName: "person.crop.circle.fill"))
        let savedPath = try await LocalProfilePhotoStore.shared.save(
            image: image,
            userID: userID,
            mode: .authenticated
        )
        XCTAssertEqual(
            LocalProfilePhotoStore.shared.pendingUploadPath(userID: userID, mode: .authenticated),
            savedPath
        )
        let session = AccountSession(
            userID: userID,
            email: "avatar-retry@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "avatar_retry", displayName: "Avatar Retry", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: "US",
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))

        await appState.signIn(email: session.email ?? "avatar-retry@example.test", password: "password")

        XCTAssertEqual(service.uploadedAvatarPaths, [savedPath])
        XCTAssertEqual(appState.currentProfile.avatarPath, savedPath)
        XCTAssertNil(LocalProfilePhotoStore.shared.pendingUploadPath(userID: userID, mode: .authenticated))
        LocalProfilePhotoStore.shared.remove(avatarPath: avatarPath)
    }

    func testProfileStoreOwnsRemoteEditedProfilePersistence() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        repository.currentProfile.id = userID
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "remote_lifter",
            displayName: "Remote Lifter",
            bio: "Keep this bio",
            avatarPath: "avatars/original.jpg",
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: Date(timeIntervalSince1970: 700_000_000),
            sexCategory: .male,
            heightCentimeters: 180,
            city: "Miami",
            region: "Florida",
            countryCode: "US",
            yearsExperience: 3,
            experienceLevel: .intermediate,
            privacy: ProfilePrivacySettings()
        ))
        let store = ProfileStore(repository: repository, profileService: service)
        var edited = repository.currentProfile
        edited.id = userID
        edited.username = "updated_lifter"
        edited.displayName = "Updated Lifter"
        edited.bio = "Training for my next total"
        edited.avatarPath = "avatars/updated.jpg"
        edited.preferredUnit = .kilograms
        edited.trainingFocus = .bodybuilding
        edited.ageGroup = "30-34"
        edited.bodyweightPounds = 205
        edited.yearsExperience = 7
        edited.cityID = UUID()
        edited.city = "Miami"
        edited.state = "Florida"
        edited.countryCode = "CA"
        let serverCityID = UUID()
        service.saveProfileResponse = AuthenticatedProfile(
            id: userID,
            username: "updated_lifter",
            displayName: "Updated Lifter",
            bio: "Keep this bio",
            avatarPath: "avatars/server-normalized.jpg",
            onboardingCompleted: true,
            preferredUnit: .kilograms,
            birthDate: Date(timeIntervalSince1970: 700_000_000),
            sexCategory: .male,
            heightCentimeters: 180,
            bodyweightPounds: 205,
            city: "Austin",
            region: "Texas",
            countryCode: "US",
            cityID: serverCityID,
            yearsExperience: 3,
            experienceLevel: .intermediate,
            privacy: ProfilePrivacySettings(
                profileAudience: .privateProfile,
                locationAudience: .privateProfile,
                showLiftVideos: false
            )
        )
        let gym = Gym(
            id: UUID(),
            name: "Downtown Strength",
            city: "Austin",
            state: "Texas",
            memberCount: 0,
            verifiedLiftCount: 0
        )
        let privacy = ProfilePrivacySettings(
            divisionAudience: .friends,
            locationAudience: .privateProfile,
            friendListAudience: .gym,
            showLiftVideos: false
        )

        let saved = try await store.saveEditedProfile(
            edited,
            primaryGym: gym,
            privacy: privacy,
            authenticated: true,
            allowUsernameChange: true
        )

        XCTAssertEqual(saved.id, userID)
        XCTAssertEqual(saved.displayName, "Updated Lifter")
        XCTAssertEqual(saved.avatarPath, "avatars/server-normalized.jpg")
        XCTAssertEqual(saved.primaryGymID, gym.id)
        XCTAssertEqual(saved.bodyweightPounds, 205)
        XCTAssertEqual(saved.cityID, serverCityID)
        XCTAssertEqual(saved.city, "Austin")
        XCTAssertEqual(saved.state, "Texas")
        XCTAssertTrue(saved.hideLiftVideos)
        XCTAssertEqual(saved.profileAudience, .privateProfile)
        let savedDraft = try XCTUnwrap(service.lastSavedProfileDraft)
        XCTAssertEqual(savedDraft.bio, "Training for my next total")
        XCTAssertEqual(savedDraft.trainingFocus, .bodybuilding)
        XCTAssertEqual(savedDraft.birthDate, Date(timeIntervalSince1970: 700_000_000))
        XCTAssertEqual(savedDraft.bodyweightPounds, 205)
        XCTAssertEqual(savedDraft.yearsExperience, 7)
        XCTAssertEqual(savedDraft.cityID, edited.cityID)
        XCTAssertEqual(savedDraft.countryCode, "CA")
        XCTAssertTrue(savedDraft.updatesPrimaryGym)
        XCTAssertEqual(savedDraft.primaryGymID, gym.id)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(SaveProfileParameters(draft: savedDraft))) as? [String: Any])
        XCTAssertEqual(payload["new_show_lift_videos"] as? Bool, false)
        XCTAssertEqual(payload["new_bodyweight_audience"] as? String, privacy.bodyweightAudience.rawValue)
        XCTAssertEqual(payload["new_primary_gym_id"] as? String, gym.id.uuidString)
        XCTAssertEqual(payload["updates_primary_gym"] as? Bool, true)
        XCTAssertEqual(savedDraft.city, "Miami")
        XCTAssertEqual(savedDraft.region, "Florida")
        XCTAssertEqual(savedDraft.privacy.locationAudience, .privateProfile)
        XCTAssertEqual(savedDraft.privacy.divisionAudience, .friends)
        XCTAssertEqual(savedDraft.privacy.friendListAudience, .gym)
        XCTAssertFalse(savedDraft.privacy.showLiftVideos)
        XCTAssertEqual(store.profiles.map(\.id), [userID])
    }

    func testProfileSaveFailureRetainsLocalPrivacyAndCanRetryWithExplicitGymRemoval() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let remote = AuthenticatedProfile(
            id: repository.currentProfile.id, username: repository.currentProfile.username,
            displayName: repository.currentProfile.displayName, bio: "", avatarPath: nil,
            onboardingCompleted: true, preferredUnit: .pounds, birthDate: Date(timeIntervalSince1970: 700_000_000),
            sexCategory: .male, heightCentimeters: 180, bodyweightPounds: 200,
            city: "Miami", region: "Florida", countryCode: "US", yearsExperience: 2,
            experienceLevel: .intermediate, privacy: ProfilePrivacySettings()
        )
        let service = TestProfileService(profile: remote)
        let store = ProfileStore(repository: repository, profileService: service)
        let original = store.currentProfile
        var requested = original
        requested.preferredUnit = .kilograms
        let privacy = ProfilePrivacySettings(profileAudience: .friends, locationAudience: .gym, showLiftVideos: false)
        service.saveProfileError = LiftRankServiceError.server("Save failed")
        do {
            _ = try await store.saveEditedProfile(requested, primaryGym: nil, privacy: privacy, authenticated: true, updatePrimaryGym: true)
            XCTFail("Save failure must reach the caller")
        } catch {
            XCTAssertEqual(store.currentProfile, original)
        }
        service.saveProfileError = nil
        let saved = try await store.saveEditedProfile(requested, primaryGym: nil, privacy: privacy, authenticated: true, updatePrimaryGym: true)
        XCTAssertEqual(saved.profileAudience, .friends)
        XCTAssertTrue(saved.hideLiftVideos)
        XCTAssertTrue(saved.primaryGymName.isEmpty)
        let draft = try XCTUnwrap(service.lastSavedProfileDraft)
        XCTAssertTrue(draft.updatesPrimaryGym)
        XCTAssertNil(draft.primaryGymID)
        XCTAssertEqual(draft.birthDate, remote.birthDate)
        XCTAssertEqual(draft.privacy, privacy)
    }

    private func waitForInitialBodyweightRead(_ service: TestProfileService, ownerID: UUID) async throws {
        let deadline = Date.now.addingTimeInterval(2)
        while !service.bodyweightReadOwners.contains(ownerID), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try XCTUnwrap(service.bodyweightReadOwners.first { $0 == ownerID }, "Expected initial history refresh")
    }

    func testBodyweightOutsideServerAcceptedRangeIsRejectedBeforeMutation() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer.make(repository: repository))

        for weight in [39.9, 1500.1] {
            do {
                try await appState.saveBodyweight(BodyweightEntry(
                    id: UUID(), week: 1, targetDate: .now, actual: weight, notes: "Invalid weight"
                ), original: nil, ownerID: repository.currentProfile.id)
                XCTFail("Expected \(weight) lb to be rejected")
            } catch LiftRankServiceError.invalidInput("Bodyweight must be between 40 and 1500 pounds.") {
                // The server's accepted range is enforced before local state changes.
            }
        }

        XCTAssertTrue(appState.bodyweightEntries.isEmpty)
    }

    func testBodyweightLogUpdatesLocalProfileAndAuthenticatedProfileService() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "bodyweight@example.test", expiresAt: .now.addingTimeInterval(3600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "bodyweight_lifter",
            displayName: "Bodyweight Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            bodyweightPounds: 220,
            city: "Miami",
            region: "Florida",
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))
        await appState.signIn(email: session.email ?? "bodyweight@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: userID)

        try await appState.saveBodyweight(BodyweightEntry(
            id: UUID(),
            week: 1,
            targetDate: Date(timeIntervalSince1970: 1_800_000_000),
            actual: 211,
            notes: "Home log"
        ), original: nil, ownerID: userID)

        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 211)
        XCTAssertEqual(appState.bodyweightEntries.last?.actual, 211)
        XCTAssertEqual(service.profile.bodyweightPounds, 211)
        XCTAssertEqual(service.updateProfileCount, 0)
        XCTAssertEqual(service.savedBodyweightEntries.last?.actual, 211)

        let savedEntry = try XCTUnwrap(service.savedBodyweightEntries.last)
        service.bodyweightDeleteError = LiftRankServiceError.server("Bodyweight delete unavailable")
        do {
            try await appState.deleteBodyweight(savedEntry, ownerID: userID)
            XCTFail("Expected deletion to report its failure")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .server("Bodyweight delete unavailable"))
        }
        XCTAssertTrue(appState.bodyweightEntries.contains(where: { $0.id == savedEntry.id }))
        XCTAssertTrue(service.deletedBodyweightIDs.isEmpty)

        service.bodyweightDeleteError = nil
        try await appState.deleteBodyweight(savedEntry, ownerID: userID)
        XCTAssertEqual(service.deletedBodyweightIDs, [savedEntry.id])
        XCTAssertFalse(appState.bodyweightEntries.contains(where: { $0.id == savedEntry.id }))
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 0)
        XCTAssertEqual(service.profile.bodyweightPounds, 0)
    }

    func testAuthenticatedBodyweightHistoryUsesServerCorrectionsAndAnEmptyHistory() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let userID = UUID()
        repository.currentProfile.id = userID
        let retainedID = UUID()
        let removedID = UUID()
        let legacyUnsentID = UUID()
        let date = Date.now
        repository.bodyweightEntries = [
            BodyweightEntry(id: retainedID, week: 1, targetDate: date, actual: 220, notes: "Old"),
            BodyweightEntry(id: removedID, week: 2, targetDate: date, actual: 230, notes: "Deleted elsewhere"),
            BodyweightEntry(id: legacyUnsentID, week: 3, targetDate: date, actual: 210, notes: "Legacy local entry")
        ]
        let session = AccountSession(userID: userID, email: nil, expiresAt: date.addingTimeInterval(3_600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "remote_weight", displayName: "Remote Weight", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: nil, city: nil,
            region: nil, countryCode: "US", yearsExperience: nil, experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let corrected = BodyweightEntry(id: retainedID, week: 1, targetDate: date, actual: 215, notes: "Corrected")
        service.remoteBodyweightEntries = [corrected]
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))
        await appState.signIn(email: "remote-weight@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: userID)
        await appState.synchronizeAuthenticatedBodyweightEntries(for: userID)
        XCTAssertEqual(repository.bodyweightEntries, [corrected])
        XCTAssertTrue(service.savedBodyweightEntries.isEmpty,
                      "Refreshing server-authoritative history must not silently replay local records.")
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 0)

        service.remoteBodyweightEntries = []
        await appState.synchronizeAuthenticatedBodyweightEntries(for: userID)
        XCTAssertTrue(repository.bodyweightEntries.isEmpty)
        XCTAssertTrue(service.savedBodyweightEntries.isEmpty)
        XCTAssertTrue(service.deletedBodyweightIDs.isEmpty)
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 0)

        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (released, finishRead) = AsyncStream<Void>.makeStream()
        var gateNextRead = true
        service.bodyweightFetchHandler = { _ in
            guard gateNextRead else { return [] }
            gateNextRead = false
            markStarted.yield()
            var release = released.makeAsyncIterator()
            _ = await release.next()
            return []
        }
        let pendingRead = Task { await appState.synchronizeAuthenticatedBodyweightEntries(for: userID) }
        var start = started.makeAsyncIterator()
        _ = await start.next()
        let newCheckIn = BodyweightEntry(id: UUID(), week: 1, targetDate: date, actual: 216, notes: "New check-in")
        service.bodyweightFetchHandler = nil
        service.remoteBodyweightEntries = nil
        try await appState.saveBodyweight(newCheckIn, original: nil, ownerID: userID)
        finishRead.finish()
        _ = await pendingRead.value
        XCTAssertEqual(repository.bodyweightEntries.map(\.id), [newCheckIn.id])
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 216)
    }

    func testWaistMeasurementsPageAndReconcileConditionalWritesForCapturedOwner() async throws {
        let ownerID = UUID()
        let entryID = UUID(uuidString: "13000000-0000-4000-8000-000000000001")!
        let otherID = UUID(uuidString: "13000000-0000-4000-8000-000000000002")!
        let original = WaistMeasurement(id: entryID, ownerID: ownerID, measuredOn: "2026-12-01", tenthsOfCentimeter: 815)
        let edited = WaistMeasurement(id: entryID, ownerID: ownerID, measuredOn: "2026-12-02", tenthsOfCentimeter: 819)
        let other = WaistMeasurement(id: otherID, ownerID: ownerID, measuredOn: "2026-11-30", tenthsOfCentimeter: 799)
        let draft = WaistMeasurement(id: UUID(), ownerID: ownerID, measuredOn: "2026-12-03", tenthsOfCentimeter: 822)
        let duplicate = WaistMeasurement(id: UUID(), ownerID: ownerID, measuredOn: original.measuredOn, tenthsOfCentimeter: 811)
        XCTAssertEqual(WaistMeasurement.tenths(from: 81.5), 815)
        XCTAssertNil(WaistMeasurement.tenths(from: 81.55))
        XCTAssertNil(WaistMeasurement.date(for: "2026-02-30", timeZone: .gmt))
        let date = try XCTUnwrap(WaistMeasurement.date(for: original.measuredOn, timeZone: .gmt))
        XCTAssertEqual(WaistMeasurement.day(for: date, timeZone: .gmt), original.measuredOn)
        XCTAssertEqual(WaistMeasurement.day(for: date, timeZone: TimeZone(secondsFromGMT: -8 * 3_600)!), "2026-11-30")

        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "waist-wire-test"
        try storage.store(key: storageKey, value: JSONEncoder().encode(Session(
            accessToken: "offline-waist-token", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://waist.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: storageKey,
                autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let transport = WaistMeasurementRequestCapture(replies: [
            .rows([original]), .rows([other]), .rows([]),
            .timeout, .rows([draft]),
            .rows([]), .rows([edited]),
            .rows([]), .rows([edited]),
            .duplicate, .rows([]),
            .timeout, .rows([]),
            .timeout, .denied
        ])
        let service = SupabaseProfileService(client: client) { try await transport.fetch($0) }

        let history = try await service.waistMeasurements(ownerID: ownerID)
        XCTAssertEqual(history, [original, other])
        try await service.saveWaistMeasurement(draft, original: nil, ownerID: ownerID)
        try await service.saveWaistMeasurement(edited, original: original, ownerID: ownerID)
        do {
            try await service.saveWaistMeasurement(original, original: original, ownerID: ownerID)
            XCTFail("A stale update must not overwrite the saved edit")
        } catch let error as WaistMeasurementConflict {
            XCTAssertEqual(error, .changed)
        }
        do {
            try await service.saveWaistMeasurement(duplicate, original: nil, ownerID: ownerID)
            XCTFail("An occupied date must keep the new draft unsaved")
        } catch let error as WaistMeasurementConflict {
            XCTAssertEqual(error, .dateOccupied)
        }
        try await service.deleteWaistMeasurement(edited, ownerID: ownerID)
        do {
            try await service.deleteWaistMeasurement(draft, ownerID: ownerID)
            XCTFail("Deletion requires a confirmed read after a timeout")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .permissionDenied)
        }
        do {
            _ = try await service.waistMeasurements(ownerID: UUID())
            XCTFail("The active token must not be used for a different owner")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }

        let requests = await transport.requests
        guard requests.count == 15 else { return XCTFail("Expected 15 requests, received \(requests.count)") }
        XCTAssertEqual(requests.compactMap(\.httpMethod),
                       ["GET", "GET", "GET", "POST", "GET", "PATCH", "GET", "PATCH", "GET",
                        "POST", "GET", "DELETE", "GET", "DELETE", "GET"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer offline-waist-token" })
        XCTAssertTrue(requests.allSatisfy { $0.url?.lastPathComponent == "waist_measurements" })
        let filters = try requests.map { request -> [String: String] in
            let url = try XCTUnwrap(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, ($0.value ?? "").lowercased()) })
        }
        XCTAssertEqual(filters[1]["id"], "gt.\(entryID.uuidString.lowercased())")
        XCTAssertEqual(filters[2]["id"], "gt.\(otherID.uuidString.lowercased())")
        XCTAssertTrue(filters.prefix(3).allSatisfy { $0["limit"] == "500" })
        for (requestIndex, expected) in [(5, original), (7, original), (11, edited), (13, draft)] {
            let query = filters[requestIndex]
            XCTAssertEqual(query["owner_id"], "eq.\(ownerID.uuidString.lowercased())")
            XCTAssertEqual(query["id"], "eq.\(expected.id.uuidString.lowercased())")
            XCTAssertEqual(query["measured_on"], "eq.\(expected.measuredOn)")
            XCTAssertEqual(query["waist_cm"], "eq.\(expected.centimeters)")
        }
        for (requestIndex, expected) in [(4, draft), (6, edited), (8, original), (10, duplicate), (12, edited), (14, draft)] {
            XCTAssertEqual(filters[requestIndex]["owner_id"], "eq.\(ownerID.uuidString.lowercased())")
            XCTAssertEqual(filters[requestIndex]["id"], "eq.\(expected.id.uuidString.lowercased())")
        }
        let insert = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests[3].httpBody)) as? [String: Any])
        XCTAssertEqual((insert["id"] as? String)?.lowercased(), draft.id.uuidString.lowercased())
        XCTAssertEqual(insert["measured_on"] as? String, draft.measuredOn)
        XCTAssertEqual(insert["waist_cm"] as? Double, 82.2)
        let patch = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests[5].httpBody)) as? [String: Any])
        XCTAssertEqual(Set(patch.keys), ["measured_on", "waist_cm"])
        XCTAssertEqual(patch["measured_on"] as? String, edited.measuredOn)
        XCTAssertEqual(patch["waist_cm"] as? Double, 81.9)
    }

    func testBodyweightPatchSendsOnlyChangedFieldsAndPreservesWireDatePrecision() async throws {
        let ownerID = UUID()
        let entryID = UUID()
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "check-in-wire-test"
        try storage.store(key: storageKey, value: JSONEncoder().encode(Session(
            accessToken: "offline-check-in-token", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://check-in.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: storageKey,
                autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let transport = BodyweightRequestCapture(ownerID: ownerID, entryID: entryID)
        let service = SupabaseProfileService(client: client) { try await transport.fetch($0) }
        let history = try await service.fetchBodyweightHistory(ownerID: ownerID)
        let serverEntry = try XCTUnwrap(history.entries.first)
        var olderDraft = serverEntry
        olderDraft.actual = 180  // Its weight was edited on the other device after this editor opened.
        var notesEdit = olderDraft
        notesEdit.notes = ""
        try await service.saveBodyweightEntry(notesEdit, original: olderDraft, ownerID: ownerID)
        let latest = try await service.fetchBodyweightHistory(ownerID: ownerID)
        XCTAssertEqual(latest.entries.first?.actual, 190)
        XCTAssertEqual(latest.entries.first?.notes, "")
        var redate = serverEntry
        redate.targetDate = redate.targetDate.addingTimeInterval(-86_400)
        try await service.saveBodyweightEntry(redate, original: serverEntry, ownerID: ownerID)

        for (code, expectedError) in [("40001", BodyweightCheckInConflict.changed), ("P0002", .unavailable)] {
            await transport.failNextPatch(with: code)
            do {
                try await service.saveBodyweightEntry(redate, original: serverEntry, ownerID: ownerID)
                XCTFail("Expected a stale measurement edit to fail")
            } catch let error as BodyweightCheckInConflict {
                XCTAssertEqual(error, expectedError)
            }
        }
        let newEntry = BodyweightEntry(id: UUID(), week: 2, targetDate: .now, actual: 188, notes: "New")
        try await service.saveBodyweightEntry(newEntry, original: nil, ownerID: ownerID)

        let mutations = await transport.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(mutations.compactMap { $0.url?.lastPathComponent },
                       Array(repeating: "patch_own_bodyweight_checkin", count: 4) + ["save_bodyweight_checkin"])
        let notesBody = try XCTUnwrap(mutations.first?.httpBody)
        let notesPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: notesBody) as? [String: Any])
        XCTAssertEqual(notesPayload["changes"] as? [String: String], ["notes": ""])
        XCTAssertEqual(notesPayload["expected"] as? [String: String], ["notes": "Before edit"])
        let datePayload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mutations[1].httpBody)) as? [String: Any])
        XCTAssertEqual(datePayload["expected"] as? [String: String], ["recorded_at": "2026-10-10T12:13:14.123456Z"])
        XCTAssertEqual(datePayload["changes"] as? [String: String], ["recorded_at": "2026-10-09T12:13:14.123456Z"])
        XCTAssertTrue(mutations.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer offline-check-in-token" })
    }

    func testBodyweightDeleteUsesNewerServerWeightAndReadFailureDoesNotReplaySave() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let ownerID = UUID()
        let session = AccountSession(userID: ownerID, email: nil, expiresAt: .now.addingTimeInterval(3_600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: ownerID, username: "checkin", displayName: "Check-In", bio: "", avatarPath: nil,
            onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil, sexCategory: .male,
            heightCentimeters: nil, bodyweightPounds: 180, city: nil, region: nil, countryCode: nil,
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session), profile: service,
            gyms: MockGymService(repository: repository), gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(), legalAcceptances: TestLegalAcceptanceService(userID: ownerID, accepted: true)
        ))
        await appState.signIn(email: "member@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: ownerID)
        let older = BodyweightEntry(id: UUID(), week: 1, targetDate: .now.addingTimeInterval(-86_400), actual: 180, notes: "")
        try await appState.saveBodyweight(older, original: nil, ownerID: ownerID)
        let newer = BodyweightEntry(id: UUID(), week: 2, targetDate: .now, actual: 189, notes: "Another device")
        service.remoteBodyweightEntries = [older, newer]
        try await appState.deleteBodyweight(older, ownerID: ownerID)
        XCTAssertEqual(repository.bodyweightEntries, [newer])
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 189)

        service.bodyweightSyncError = LiftRankServiceError.networkUnavailable
        let newEntry = BodyweightEntry(id: UUID(), week: 3, targetDate: .now.addingTimeInterval(1), actual: 191, notes: "")
        try await appState.saveBodyweight(newEntry, original: nil, ownerID: ownerID)
        XCTAssertEqual(service.savedBodyweightEntries.filter { $0.id == newEntry.id }.count, 1)
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 189)
        XCTAssertEqual(repository.bodyweightEntries, [newer])
        XCTAssertEqual(appState.pendingBodyweightRefreshOwnerID, ownerID)
        let wrongOwner = UUID()
        let wrongOwnerRefreshed = await appState.retryPendingBodyweightRefresh(for: wrongOwner)
        XCTAssertFalse(wrongOwnerRefreshed)
        XCTAssertFalse(service.bodyweightReadOwners.contains(wrongOwner))
        let failedRetry = await appState.retryPendingBodyweightRefresh(for: ownerID)
        XCTAssertFalse(failedRetry)
        XCTAssertEqual(appState.pendingBodyweightRefreshOwnerID, ownerID)
        service.bodyweightSyncError = nil
        let refreshed = await appState.retryPendingBodyweightRefresh(for: ownerID)
        XCTAssertTrue(refreshed)
        XCTAssertNil(appState.pendingBodyweightRefreshOwnerID)
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 191)
        XCTAssertEqual(service.savedBodyweightEntries.filter { $0.id == newEntry.id }.count, 1)
    }

    func testPublicProfileLinkRequiresSeparatePermissionAndMatchingViewer() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let viewerID = repository.currentProfile.id
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: viewerID, username: "viewer", displayName: "Viewer", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: nil, city: nil,
            region: nil, countryCode: nil, yearsExperience: nil, experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let targetID = UUID()
        let store = ProfileStore(repository: repository, profileService: service)
        let card = try await store.publicProfile(userID: targetID)
        XCTAssertEqual(card?.id, targetID)
        let restricted = try await store.hasPublicProfileLink(userID: targetID)
        XCTAssertFalse(restricted)
        service.publicLinkHandler = { target, viewer in
            XCTAssertEqual(viewer, viewerID)
            return target == targetID
        }
        let allowed = try await store.hasPublicProfileLink(userID: targetID)
        XCTAssertTrue(allowed)
        let otherTarget = try await store.hasPublicProfileLink(userID: UUID())
        XCTAssertFalse(otherTarget)
        service.publicLinkHandler = { _, _ in
            repository.currentProfile.id = UUID()
            return true
        }
        let stale = try await store.hasPublicProfileLink(userID: targetID)
        XCTAssertFalse(stale)
    }

    func testVisitorProfileDenialEvictsPreviouslyVisibleFields() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let viewerID = repository.currentProfile.id
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: viewerID, username: "viewer", displayName: "Viewer", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: nil, city: nil,
            region: nil, countryCode: nil, yearsExperience: nil, experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let targetID = UUID()
        let card = PublicProfileCard(
            id: targetID, username: "athlete", displayName: "Athlete", bio: "", avatarPath: nil,
            ageBand: "25-29", sexCategory: .male, city: "Miami", region: "Florida", countryCode: "US",
            primaryGymID: UUID(), primaryGymName: "Example Gym", bodyweightPounds: 190,
            bodyweightLastUpdatedAt: .now
        )
        service.profileCardHandler = { target, viewer in
            XCTAssertEqual(target, targetID)
            XCTAssertEqual(viewer, viewerID)
            return card
        }
        let store = ProfileStore(repository: repository, profileService: service)
        let permitted = try await store.publicProfile(userID: targetID)
        XCTAssertEqual(permitted?.city, "Miami")

        service.profileCardHandler = { _, _ in throw LiftRankServiceError.permissionDenied }
        do {
            _ = try await store.publicProfile(userID: targetID)
            XCTFail("Expected access denial")
        } catch let error as LiftRankServiceError { XCTAssertEqual(error, .permissionDenied) }
        let redacted = try XCTUnwrap(store.profile(id: targetID))
        XCTAssertTrue(redacted.hideCity)
        XCTAssertTrue(redacted.hideBodyweight)
        XCTAssertTrue(redacted.hideGym)
        XCTAssertEqual(redacted.city, "")
        XCTAssertEqual(redacted.bodyweightPounds, 0)

        // A late response cannot restore fields after a newer request denied access.
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (released, finishRead) = AsyncStream<Void>.makeStream()
        service.profileCardHandler = { _, _ in
            markStarted.yield()
            var release = released.makeAsyncIterator()
            _ = await release.next()
            return card
        }
        let oldRequest = Task { try await store.publicProfile(userID: targetID) }
        var start = started.makeAsyncIterator()
        _ = await start.next()
        service.profileCardHandler = { _, _ in throw LiftRankServiceError.permissionDenied }
        do {
            _ = try await store.publicProfile(userID: targetID)
            XCTFail("Expected the current request to deny access")
        } catch let error as LiftRankServiceError { XCTAssertEqual(error, .permissionDenied) }
        finishRead.finish()
        do {
            _ = try await oldRequest.value
            XCTFail("Expected a superseded response to be ignored")
        } catch is CancellationError {}
        XCTAssertEqual(store.profile(id: targetID)?.city, "")

        let (switchStarted, markSwitchStarted) = AsyncStream<Void>.makeStream()
        let (switchReleased, finishSwitchRead) = AsyncStream<Void>.makeStream()
        service.profileCardHandler = { _, _ in
            markSwitchStarted.yield()
            var release = switchReleased.makeAsyncIterator()
            _ = await release.next()
            return card
        }
        let previousViewerRequest = Task { try await store.publicProfile(userID: targetID) }
        var switchStart = switchStarted.makeAsyncIterator()
        _ = await switchStart.next()
        repository.currentProfile.id = UUID()
        repository.profiles = []
        finishSwitchRead.finish()
        do {
            _ = try await previousViewerRequest.value
            XCTFail("Expected the previous viewer's response to be ignored")
        } catch is CancellationError {}
        XCTAssertNil(store.profile(id: targetID))
    }

    func testPlaybackRefreshesExpiredAssetURLsAndDoesNotReuseThemOnDenial() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        repository.seedDemoLeaderboardDataIfNeeded()
        let media = PlaybackSigningService()
        var now = Date.now
        let store = CompetitionStore(repository: repository, mediaUploadService: media, now: { now })
        var lift = try XCTUnwrap(repository.lifts.first)
        lift.videoAssetID = UUID()
        lift.localVideoURL = nil
        lift.remoteVideoURL = URL(string: "https://example.test/expired")
        repository.lifts = [lift]

        let first = await store.playbackURL(for: lift)
        let cached = await store.playbackURL(for: lift)
        XCTAssertEqual(first?.lastPathComponent, "1")
        XCTAssertEqual(cached, first)
        XCTAssertEqual(media.viewers, [repository.currentProfile.id])
        XCTAssertEqual(repository.lifts.first?.remoteVideoURL, lift.remoteVideoURL)

        now = now.addingTimeInterval(301)
        let renewed = await store.playbackURL(for: lift)
        XCTAssertEqual(renewed?.lastPathComponent, "2")

        let newViewerID = UUID()
        repository.currentProfile.id = newViewerID
        let newViewerURL = await store.playbackURL(for: lift)
        XCTAssertEqual(newViewerURL?.lastPathComponent, "3")
        XCTAssertEqual(media.viewers.last, newViewerID)

        now = now.addingTimeInterval(301)
        media.denied = true
        let denied = await store.playbackURL(for: lift)
        XCTAssertNil(denied)
    }

    func testBodyweightHistorySyncFailureDoesNotSignOutAuthenticatedAccount() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let session = AccountSession(
            userID: userID,
            email: "bodyweight-sync@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "bodyweight_sync", displayName: "Bodyweight Sync", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: 205,
            city: nil, region: nil, countryCode: "US", yearsExperience: nil,
            experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        service.bodyweightSyncError = LiftRankServiceError.server("Bodyweight history unavailable")
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))

        await appState.signIn(email: session.email ?? "bodyweight-sync@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertNotNil(appState.accountSession)
        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 205)
    }

    func testFailedAuthenticatedBodyweightCheckInDoesNotCreateLocalServerDrift() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let session = AccountSession(
            userID: userID,
            email: "bodyweight-write@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "bodyweight_write", displayName: "Bodyweight Write", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: 205,
            city: nil, region: nil, countryCode: "US", yearsExperience: nil,
            experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        service.bodyweightSaveError = LiftRankServiceError.server("Bodyweight check-in unavailable")
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))
        await appState.signIn(email: session.email ?? "bodyweight-write@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: userID)

        let entry = BodyweightEntry(
            id: UUID(), week: 1, targetDate: .now, actual: 212, notes: "Should not drift"
        )
        do {
            try await appState.saveBodyweight(entry, original: nil, ownerID: userID)
            XCTFail("Expected save to report its failure")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .server("Bodyweight check-in unavailable"))
        }

        XCTAssertEqual(appState.currentProfile.bodyweightPounds, 205)
        XCTAssertFalse(appState.bodyweightEntries.contains(where: { $0.id == entry.id }))
        XCTAssertEqual(service.profile.bodyweightPounds, 205)
    }

    func testBodyweightHistoryDoesNotOverrideCurrentProfileWeight() {
        XCTAssertEqual(
            ProfileDataAuthority.currentBodyweight(profilePounds: 205, historyFallbackPounds: 183.2),
            205
        )
        XCTAssertEqual(
            ProfileDataAuthority.currentBodyweight(profilePounds: 0, historyFallbackPounds: 183.2),
            183.2
        )
        XCTAssertEqual(
            ProfileDataAuthority.currentBodyweight(profilePounds: 0, historyFallbackPounds: nil),
            0
        )
    }

    func testLatestLoggedBodyweightUsesNewestDatedEntryRegardlessOfArrayOrder() {
        let older = BodyweightEntry(
            id: UUID(), week: 1, targetDate: Date(timeIntervalSince1970: 1_000), actual: 220, notes: ""
        )
        let newer = BodyweightEntry(
            id: UUID(), week: 2, targetDate: Date(timeIntervalSince1970: 2_000), actual: 211, notes: ""
        )

        XCTAssertEqual(
            ProfileDataAuthority.latestLoggedBodyweight(profilePounds: 220, entries: [newer, older]),
            211
        )
        XCTAssertEqual(
            ProfileDataAuthority.latestLoggedBodyweight(profilePounds: 220, entries: [older, BodyweightEntry(id: UUID(), week: 2, targetDate: newer.targetDate, actual: nil, notes: "")]),
            220
        )
    }

    func testBodyweightUploadDoesNotRestoreSignedOutProfile() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let session = AccountSession(
            userID: userID,
            email: "bodyweight-race@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "bodyweight_race", displayName: "Bodyweight Race", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, bodyweightPounds: 200,
            city: nil, region: nil, countryCode: "US", yearsExperience: nil,
            experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))
        await appState.signIn(email: session.email ?? "bodyweight-race@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: userID)
        service.holdBodyweightSave = true

        let pending = Task {
            try await appState.saveBodyweight(BodyweightEntry(
                id: UUID(), week: 1, targetDate: .now, actual: 210, notes: "Pending"
            ), original: nil, ownerID: userID)
        }
        while !service.bodyweightSaveStarted {
            await Task.yield()
        }
        await appState.signOutAccount()
        service.releaseBodyweightSave()
        try await pending.value

        XCTAssertEqual(service.updateProfileCount, 0)
        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertEqual(repository.currentProfile.id, MockData.emptyProfile.id)
        XCTAssertTrue(repository.bodyweightEntries.isEmpty)
    }

    func testKilogramBodyweightLogStoresPoundsAndDisplaysConsistently() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "bodyweight-kg@example.test", expiresAt: .now.addingTimeInterval(3600))
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "bodyweight_kg_lifter",
            displayName: "Bodyweight KG Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .kilograms,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            bodyweightPounds: 0,
            city: "Miami",
            region: "Florida",
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let appState = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: service,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: userID, accepted: true)
        ))
        await appState.signIn(email: session.email ?? "bodyweight-kg@example.test", password: "password")
        XCTAssertEqual(appState.accountStatus, .authenticated)
        try await waitForInitialBodyweightRead(service, ownerID: userID)

        let poundsFromKilogramInput = MeasurementFormatting.convert(100, from: .kilograms, to: .pounds)
        try await appState.saveBodyweight(BodyweightEntry(
            id: UUID(),
            week: 1,
            targetDate: Date(timeIntervalSince1970: 1_800_000_000),
            actual: poundsFromKilogramInput,
            notes: "Progress log"
        ), original: nil, ownerID: userID)

        XCTAssertEqual(appState.currentProfile.bodyweightPounds, poundsFromKilogramInput, accuracy: 0.001)
        XCTAssertEqual(appState.bodyweightEntries.last?.actual ?? 0, poundsFromKilogramInput, accuracy: 0.001)
        XCTAssertEqual(service.profile.bodyweightPounds ?? 0, poundsFromKilogramInput, accuracy: 0.001)
        XCTAssertEqual(
            MeasurementFormatting.formatBodyweight(appState.currentProfile.bodyweightPounds, preferredUnit: appState.currentProfile.preferredUnit),
            "100 kg"
        )
        XCTAssertEqual(
            MeasurementFormatting.formatBodyweightOrDash(appState.bodyweightEntries.last?.actual, preferredUnit: appState.currentProfile.preferredUnit),
            "100 kg"
        )
    }

    func testProfileStoreAllowsEditedProfileWithoutPrimaryGym() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        repository.currentProfile.id = userID
        let originalGymID = repository.currentProfile.primaryGymID
        let originalGymName = repository.currentProfile.primaryGymName
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "remote_lifter",
            displayName: "Remote Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: true,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: 180,
            city: "Miami",
            region: "Florida",
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let store = ProfileStore(repository: repository, profileService: service)
        var edited = repository.currentProfile
        edited.id = userID
        edited.username = "updated_lifter"
        edited.displayName = "Updated Lifter"
        edited.city = "Miami"
        edited.state = "Florida"

        let saved = try await store.saveEditedProfile(
            edited,
            primaryGym: nil,
            privacy: ProfilePrivacySettings(),
            authenticated: true
        )

        XCTAssertEqual(saved.displayName, "Updated Lifter")
        XCTAssertEqual(saved.username, "remote_lifter")
        XCTAssertEqual(service.usernameChangeCount, 0)
        XCTAssertEqual(saved.primaryGymID, originalGymID)
        XCTAssertEqual(saved.primaryGymName, originalGymName)
        XCTAssertEqual(saved.city, "Miami")
        XCTAssertEqual(saved.state, "Florida")
    }

    func testProfileStoreOwnsAuthenticatedLoadAndOnboardingSave() async throws {
        let repository = DemoRepository()
        let userID = UUID()
        let service = TestProfileService(profile: AuthenticatedProfile(
            id: userID,
            username: "new_lifter",
            displayName: "New Lifter",
            bio: "",
            avatarPath: nil,
            onboardingCompleted: false,
            preferredUnit: .pounds,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            city: nil,
            region: nil,
            countryCode: "US",
            yearsExperience: nil,
            experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        let store = ProfileStore(repository: repository, profileService: service)

        let loaded = try await store.fetchAuthenticatedProfile()
        store.applyAuthenticatedProfile(loaded, retainingDemoProfiles: false)
        XCTAssertEqual(loaded.id, userID)
        XCTAssertEqual(store.profiles.map(\.id), [userID])
        XCTAssertEqual(store.currentProfile.bio, loaded.bio)

        let cityID = UUID()
        _ = try await store.changeAuthenticatedUsername("ready_lifter", retainingDemoProfiles: false)
        let saved = try await store.saveAuthenticatedProfile(ProfileDraft(
            username: "ready_lifter",
            displayName: "Ready Lifter",
            bio: "Ready to compete",
            preferredUnit: .kilograms,
            birthDate: nil,
            sexCategory: .male,
            heightCentimeters: nil,
            cityID: cityID,
            city: "Austin",
            region: "Texas",
            countryCode: "US",
            yearsExperience: 2,
            experienceLevel: .intermediate,
            privacy: ProfilePrivacySettings(locationAudience: .privateProfile),
            completesOnboarding: true
        ), retainingDemoProfiles: false)

        XCTAssertTrue(saved.onboardingCompleted)
        XCTAssertEqual(store.currentProfile.username, "ready_lifter")
        XCTAssertEqual(store.currentProfile.cityID, cityID)
        XCTAssertEqual(store.currentProfile.city, "Austin")
        XCTAssertEqual(store.currentProfile.state, "Texas")
        XCTAssertEqual(service.profile.cityID, cityID)
        XCTAssertEqual(service.profile.city, "Austin")
        XCTAssertEqual(service.profile.region, "Texas")
        XCTAssertEqual(service.profile.countryCode, "US")
        XCTAssertEqual(
            ProfileDisplayFormatting.location(city: store.currentProfile.city, region: store.currentProfile.state),
            "Austin, Texas"
        )
        XCTAssertEqual(store.profiles.map(\.id), [userID])
    }

    func testAnalyticsStoreBuildsDeterministicEventsAndIgnoresMissingUser() async throws {
        let service = TestAnalyticsCaptureService()
        let eventID = UUID()
        let userID = UUID()
        let occurredAt = Date(timeIntervalSince1970: 1_700_000_000)
        let store = AnalyticsStore(
            service: service,
            makeID: { eventID },
            now: { occurredAt }
        )

        await store.track(.weeklyReturn, userID: nil)
        XCTAssertTrue(service.events.isEmpty)

        await store.track(.workoutCompleted, userID: userID, properties: ["workout_id": "test-workout"])
        let event = try XCTUnwrap(service.events.first)
        XCTAssertEqual(event.id, eventID)
        XCTAssertEqual(event.userID, userID)
        XCTAssertEqual(event.name, .workoutCompleted)
        XCTAssertEqual(event.occurredAt, occurredAt)
        XCTAssertEqual(event.properties, ["workout_id": "test-workout"])
    }

    func testAnalyticsConsentDefaultsOffAndIsScopedPerAccount() {
        let suiteName = "AnalyticsConsentTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let firstUser = UUID()
        let secondUser = UUID()

        XCTAssertFalse(AnalyticsStore.isSharingEnabled(for: firstUser, defaults: defaults))
        XCTAssertFalse(AnalyticsStore.isSharingEnabled(for: secondUser, defaults: defaults))

        defaults.set(false, forKey: AnalyticsStore.consentKey(for: firstUser))
        XCTAssertFalse(AnalyticsStore.isSharingEnabled(for: firstUser, defaults: defaults))
        defaults.set(true, forKey: AnalyticsStore.consentKey(for: firstUser))

        XCTAssertTrue(AnalyticsStore.isSharingEnabled(for: firstUser, defaults: defaults))
        XCTAssertFalse(AnalyticsStore.isSharingEnabled(for: secondUser, defaults: defaults))
    }

    func testPushSigningEnvironmentMapsOnlySupportedValues() {
        XCTAssertEqual(NotificationStore.pushEnvironment(signingEnvironment: "development"), "sandbox")
        XCTAssertEqual(NotificationStore.pushEnvironment(signingEnvironment: "production"), "production")
        XCTAssertNil(NotificationStore.pushEnvironment(signingEnvironment: nil))
        XCTAssertNil(NotificationStore.pushEnvironment(signingEnvironment: "staging"))
        XCTAssertNil(NotificationStore.pushEnvironment(signingEnvironment: ""))
    }

    func testProfileStoreOwnsGymMembershipLimitAndPrimaryReassignment() {
        let repository = DemoRepository()
        let primary = Gym(id: UUID(), name: "Primary", city: "Miami", state: "Florida", memberCount: 10, verifiedLiftCount: 2)
        let secondary = Gym(id: UUID(), name: "Secondary", city: "Miami", state: "Florida", memberCount: 5, verifiedLiftCount: 1)
        let overflow = Gym(id: UUID(), name: "Overflow", city: "Miami", state: "Florida", memberCount: 3, verifiedLiftCount: 0)
        repository.gyms = [primary, secondary, overflow]
        repository.currentProfile.primaryGymID = primary.id
        repository.currentProfile.primaryGymName = primary.name
        repository.joinedGymIDs = [primary.id]
        let store = ProfileStore(repository: repository)

        XCTAssertTrue(store.joinGym(secondary, maximumMemberships: 2))
        XCTAssertFalse(store.joinGym(overflow, maximumMemberships: 2))
        XCTAssertEqual(store.joinedGymCount, 2)

        store.leaveGym(primary)
        XCTAssertFalse(store.isGymJoined(primary.id))
        XCTAssertEqual(store.currentProfile.primaryGymID, secondary.id)

        store.leaveGym(secondary)
        XCTAssertFalse(store.isGymJoined(secondary.id))
        XCTAssertTrue(store.canJoinAnotherGym(maximumMemberships: 2))
    }

    func testSessionStoreOwnsAccountLifecycleState() {
        let store = SessionStore()
        let session = AccountSession(
            userID: UUID(),
            email: "lifter@example.com",
            expiresAt: .now.addingTimeInterval(3_600)
        )

        XCTAssertEqual(store.status, .restoring)
        XCTAssertFalse(store.isAuthenticated)
        XCTAssertTrue(store.beginOperation())
        XCTAssertFalse(store.beginOperation())

        store.updateSession(session)
        store.transition(to: .authenticated)
        store.endOperation()

        XCTAssertEqual(store.session, session)
        XCTAssertTrue(store.isAuthenticated)
        XCTAssertFalse(store.isOperationInProgress)
    }

    func testCurrentLegalDocumentsCoverImplementedDataAndTrainingRisk() {
        let documents = Dictionary(uniqueKeysWithValues: LegalDocument.current.map { document in
            (document.kind, document.sections.map(\.body).joined(separator: " ").lowercased())
        })

        XCTAssertEqual(Set(documents.keys), Set(LegalDocumentKind.allCases))
        let privacy = documents[.privacy] ?? ""
        XCTAssertTrue(privacy.contains("email"))
        XCTAssertTrue(privacy.contains("workout"))
        XCTAssertTrue(privacy.contains("photo") || privacy.contains("video"))
        XCTAssertTrue(privacy.contains("location") || privacy.contains("city"))

        let terms = documents[.terms] ?? ""
        XCTAssertTrue(terms.contains("community"))
        XCTAssertTrue(terms.contains("ranking"))

        let disclaimer = documents[.fitnessDisclaimer] ?? ""
        XCTAssertTrue(disclaimer.contains("injury"))
        XCTAssertTrue(disclaimer.contains("medical"))
    }

    func testSessionStoreClearsRemoteAccountStateWithoutChangingRoute() {
        let store = SessionStore(status: .authenticated)
        store.updateOutstandingLegalDocuments(LegalDocument.current)
        store.message = "Temporary error"

        store.clearRemoteAccountState()

        XCTAssertEqual(store.status, .authenticated)
        XCTAssertNil(store.session)
        XCTAssertTrue(store.outstandingLegalDocuments.isEmpty)
        XCTAssertEqual(store.message, "Temporary error")
    }

    func testSessionStoreOwnsAuthenticationLegalAndDeletionServiceBoundaries() async throws {
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "lifter@example.com", expiresAt: .now.addingTimeInterval(3_600))
        let authentication = TestSessionAuthenticationService(session: session)
        let legal = TestSessionLegalAcceptanceService(userID: userID)
        let deletion = TestAccountDeletionService()
        let store = SessionStore(
            authenticationService: authentication,
            legalAcceptanceService: legal,
            accountDeletionService: deletion
        )

        let restored = try await store.restoreAccountSession()
        let signedIn = try await store.signIn(email: "lifter@example.com", password: "password")
        let outstanding = try await store.refreshLegalAcceptanceStatus()
        XCTAssertEqual(restored.session, session)
        XCTAssertEqual(signedIn, session)
        XCTAssertEqual(outstanding, LegalDocument.current)
        XCTAssertEqual(store.status, .needsLegalAcceptance)

        try await store.acceptCurrentLegalDocuments()
        XCTAssertEqual(legal.acceptedDocuments, LegalDocument.current)
        XCTAssertTrue(store.outstandingLegalDocuments.isEmpty)
        XCTAssertEqual(store.status, .authenticated)

        let deletionConfirmedForCurrentOwner = try await store.deleteAuthenticatedAccount()
        XCTAssertTrue(deletionConfirmedForCurrentOwner)
        XCTAssertEqual(deletion.deletedOwnerIDs, [userID])
        XCTAssertEqual(authentication.signOutCount, 0)
        try await store.signOut()
        XCTAssertEqual(authentication.signOutCount, 1)
    }

    func testLocalSignOutClearsAccountAfterRemoteRevocationFailure() async throws {
        let requests = WorkoutSyncMockURLProtocol.state
        requests.reset()
        defer { requests.reset() }
        requests.enqueueHTTPResponses([(400, Data(#"{"error_code":"session_not_found","msg":"Session expired"}"#.utf8))])
        let id = session.userID
        let client = try makeLocalSupabaseClient(authenticatedUserID: id)
        let url = try XCTUnwrap(URL(string: "https://workout-sync.test"))
        let authentication = SupabaseAuthenticationService(client: client, serverURL: url) { _ in
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: ["id": id.uuidString]), response)
        }
        let state = makeState(authentication: authentication, onboardingCompleted: true)
        await state.restoreAccount()
        XCTAssertTrue(state.isAuthenticated)
        await state.signOutAccount()
        XCTAssertEqual(requests.requests.last?.url?.path, "/auth/v1/logout")
        XCTAssertNil(client.auth.currentSession)
        XCTAssertNil(state.accountSession)
        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertTrue(state.accountMessage?.contains("on this device") == true)
    }

    func testSignOutFailureWithSessionRetainsAccount() async {
        let authentication = TestSessionAuthenticationService(session: session)
        authentication.signOutRequest = { throw LiftRankServiceError.server("Still signed in") }
        let state = makeState(authentication: authentication, onboardingCompleted: true)
        await state.restoreAccount()
        await state.signOutAccount()
        XCTAssertEqual(state.accountSession, session)
        XCTAssertTrue(state.isAuthenticated)
    }

    func testLateLocalSignOutCannotClearReplacementSession() async throws {
        let authentication = TestSessionAuthenticationService(session: session)
        let store = SessionStore(status: .authenticated, session: session, authenticationService: authentication)
        authentication.signOutRequest = {
            store.updateSession(nil)
            store.updateSession(self.session)
            throw LocalSignOutCompleted()
        }
        let shouldClear = try await store.signOut()
        XCTAssertFalse(shouldClear)
        XCTAssertEqual(store.session, session)
        XCTAssertNil(store.message)
    }

    func testDeferredAccountDeletionPreservesSessionDraftAndPushRegistration() async throws {
        let authentication = TestSessionAuthenticationService(session: session)
        let deletion = TestAccountDeletionService()
        let notifications = TestPushNotificationService()
        let deferralMessage = "Your account was not deleted. Try again later or contact support."
        deletion.request = { throw LiftRankServiceError.server(deferralMessage) }
        let state = makeState(authentication: authentication, onboardingCompleted: true,
                              notifications: notifications, deletion: deletion)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .authenticated)
        XCTAssertTrue(state.startFreestyleWorkoutInstance())
        let draftID = try XCTUnwrap(state.activeWorkout?.id)

        await state.deleteAuthenticatedAccount()
        XCTAssertEqual(state.accountSession, session)
        XCTAssertEqual(state.activeWorkout?.id, draftID)
        XCTAssertEqual(state.accountMessage, deferralMessage)
        XCTAssertEqual(deletion.deletedOwnerIDs, [session.userID])
        XCTAssertTrue(notifications.revokedDeviceIDs.isEmpty)
        XCTAssertEqual(authentication.signOutCount, 0)

        await state.signOutAccount()
        XCTAssertEqual(notifications.revokedDeviceIDs.count, 1)
        XCTAssertEqual(authentication.signOutCount, 1)
    }

    func testDeletionResponseCannotClearAnAccountThatSwitchedAwayAndBack() async throws {
        let deletion = TestAccountDeletionService()
        let store = SessionStore(status: .authenticated, session: session, accountDeletionService: deletion)
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        deletion.request = {
            signalStart.yield()
            var iterator = released.makeAsyncIterator()
            _ = await iterator.next()
        }
        let request = Task { try await store.deleteAuthenticatedAccount() }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        store.updateSession(AccountSession(userID: UUID(), email: nil, expiresAt: nil))
        store.updateSession(session)
        release.finish()

        let confirmedForCurrentAccount = try await request.value
        XCTAssertFalse(confirmedForCurrentAccount)
        XCTAssertEqual(store.session, session)
    }

    func testSessionRestoreDiscardsStaleAbsenceAndErrorsAfterAccountSwitchBack() async throws {
        for shouldThrow in [false, true] {
            let authentication = TestSessionAuthenticationService(session: session)
            let store = SessionStore(status: .authenticated, session: session, authenticationService: authentication)
            let (started, signalStart) = AsyncStream<Void>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            authentication.restoreRequest = {
                signalStart.yield()
                var iterator = released.makeAsyncIterator()
                _ = await iterator.next()
                if shouldThrow { throw LiftRankServiceError.networkUnavailable }
                return nil
            }
            let restore = Task { try await store.restoreAccountSession() }
            var iterator = started.makeAsyncIterator()
            _ = await iterator.next()
            store.updateSession(AccountSession(userID: UUID(), email: nil, expiresAt: nil))
            store.updateSession(session)
            release.finish()
            do {
                _ = try await restore.value
                XCTFail("Expected the old restore to be cancelled")
            } catch is CancellationError {}
            XCTAssertEqual(store.session, session)
            XCTAssertEqual(store.status, .authenticated)
        }
    }

    func testSupabaseSessionRestoreRequiresFreshMatchingAuthResponse() async throws {
        let ownerID = UUID()
        let url = try XCTUnwrap(URL(string: "https://restore.example.test"))
        let storage = InMemorySupabaseAuthStorage()
        let key = "restore-wire-test"
        let cached = Session(
            accessToken: "offline-restore-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-restore-refresh",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        try storage.store(key: key, value: JSONEncoder().encode(cached))
        let client = SupabaseClient(
            supabaseURL: url, supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: key, autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let valid = "{\"id\":\"\(ownerID)\"}"
        for (status, json, outcome) in [
            (200, valid, "valid"),
            (201, valid, "unverified"),
            (200, "{\"id\":\"\(UUID())\"}", "unverified"),
            (401, "{\"message\":\"Unauthorized\"}", "unverified"),
            (404, "{\"code\":\"user_not_found\"}", "missing"),
            (403, "{\"code\":403,\"error_code\":\"session_not_found\"}", "missing"),
            (403, "{\"code\":\"user_not_found\",\"error_code\":\"bad_jwt\"}", "unverified"),
            (503, "{\"code\":\"user_not_found\"}", "unverified"),
        ] {
            let service = SupabaseAuthenticationService(client: client, serverURL: url) { request in
                XCTAssertEqual(request.url?.path, "/auth/v1/user")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-restore-owner")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Supabase-Api-Version"), "2024-01-01")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache, no-store")
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: nil
                ))
                return (Data(json.utf8), response)
            }
            do {
                let restored = try await service.restoreSession()
                XCTAssertNotEqual(outcome, "unverified")
                XCTAssertEqual(restored?.userID, outcome == "valid" ? ownerID : nil)
            } catch let error as LiftRankServiceError {
                XCTAssertEqual(outcome, "unverified")
                XCTAssertEqual(error, .server("Couldn’t verify your account. Check your connection and try again."))
            }
            XCTAssertEqual(client.auth.currentSession?.accessToken, cached.accessToken)
        }

        var next = cached
        next.user.id = UUID()
        next.accessToken = "offline-next-account"
        for code in ["user_not_found", "session_not_found"] {
            try storage.store(key: key, value: JSONEncoder().encode(cached))
            let (requests, started) = AsyncStream<URLRequest>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            let service = SupabaseAuthenticationService(client: client, serverURL: url) { request in
                started.yield(request)
                var iterator = released.makeAsyncIterator()
                _ = await iterator.next()
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: XCTUnwrap(request.url), statusCode: 403, httpVersion: nil, headerFields: nil
                ))
                return (Data("{\"code\":\"\(code)\"}".utf8), response)
            }
            let restore = Task { try await service.restoreSession() }
            var iterator = requests.makeAsyncIterator()
            let request = await iterator.next()
            XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer offline-restore-owner")
            try storage.store(key: key, value: JSONEncoder().encode(next))
            release.finish()
            do {
                _ = try await restore.value
                XCTFail("A suspended Auth response belonged to the old account")
            } catch let error as LiftRankServiceError {
                XCTAssertEqual(error, .server("Couldn’t verify your account. Check your connection and try again."))
            }
            XCTAssertEqual(client.auth.currentSession?.user.id, next.user.id)
            XCTAssertEqual(client.auth.currentSession?.accessToken, next.accessToken)
        }
    }

    func testDeletionTransportConfirmsOnlyExactReceiptOrAuthUserAbsence() async throws {
        let ownerID = UUID()
        let serverURL = try XCTUnwrap(URL(string: "https://deletion.example.test"))
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "deletion-wire-test"
        let originalSession = Session(
            accessToken: "offline-delete-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-delete-refresh",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        var switchedSession = originalSession
        switchedSession.user.id = UUID()
        switchedSession.accessToken = "offline-new-owner"
        switchedSession.refreshToken = "offline-new-refresh"
        let switchedSessionData = try JSONEncoder().encode(switchedSession)
        let client = SupabaseClient(
            supabaseURL: serverURL, supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: storageKey, autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let deferred = LiftRankServiceError.server("Your account was not deleted. Try again later or contact support.")
        let unconfirmed = LiftRankServiceError.server("We couldn’t confirm that your account was deleted. Try again or contact support.")

        for (status, code, expected) in [
            (204, nil, nil),
            (503, "account_deletion_deferred", deferred),
            (500, "user_not_found", nil),
            (500, "session_not_found", unconfirmed),
            (500, "bad_jwt", unconfirmed),
        ] as [(Int, String?, LiftRankServiceError?)] {
            try storage.store(key: storageKey, value: JSONEncoder().encode(originalSession))
            let service = SupabaseAccountDeletionService(client: client, serverURL: serverURL) { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-delete-owner")
                let url = try XCTUnwrap(request.url)
                if url.path == "/functions/v1/delete-account" {
                    XCTAssertEqual(request.httpMethod, "POST")
                    if status != 500 { try storage.store(key: storageKey, value: switchedSessionData) }
                    let data = status == 503 ? Data("{\"code\":\"account_deletion_deferred\"}".utf8) : Data()
                    return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
                }
                XCTAssertEqual(url.path, "/auth/v1/user")
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(status, 500, "Known function replies require no Auth probe")
                try storage.store(key: storageKey, value: switchedSessionData)
                let data = Data("{\"code\":\"\(code ?? "")\"}".utf8)
                return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)))
            }
            do {
                try await service.deleteAccount(ownerID: ownerID, appleAuthorizationCode: nil)
                XCTAssertNil(expected)
            } catch let error as LiftRankServiceError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(client.auth.currentSession?.user.id, switchedSession.user.id)
        }
    }

    func testSignupConfirmationAndResendErrorsAreReported() async {
        let email = "new-lifter@example.test"
        let authentication = TestAuthenticationService(session: session)
        authentication.requiresEmailConfirmation = true
        let state = makeState(authentication: authentication, onboardingCompleted: true)

        await state.signUp(email: email, password: "valid-password-123")

        XCTAssertEqual(authentication.signUpEmails, [email])
        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertEqual(state.accountMessage, "Check your email to confirm your account, then sign in.")

        authentication.resendConfirmationError = LiftRankServiceError.server("Confirmation could not be sent.")
        await state.resendConfirmationEmail(email: email)
        XCTAssertEqual(state.accountMessage, "Confirmation could not be sent.")

        authentication.resendConfirmationError = nil
        await state.resendConfirmationEmail(email: email)
        XCTAssertEqual(authentication.resentConfirmationEmails, [email, email])
        XCTAssertEqual(state.accountMessage, "A new confirmation email is on the way.")
    }

    @MainActor
    func testSessionStoreDoesNotApplyLegalResponseAfterAccountChanges() async throws {
        let userID = UUID()
        let legal = GatedSessionLegalAcceptanceService()
        let store = SessionStore(
            status: .authenticated,
            session: AccountSession(userID: userID, email: "legal-race@example.test", expiresAt: .now),
            legalAcceptanceService: legal
        )
        let refresh = Task { try await store.refreshLegalAcceptanceStatus() }

        while !legal.requestStarted {
            await Task.yield()
        }
        store.updateSession(nil)
        store.transition(to: .signedOut)
        legal.release()

        do {
            _ = try await refresh.value
            XCTFail("Expected stale legal response to be rejected")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }
        XCTAssertEqual(store.status, .signedOut)
        XCTAssertTrue(store.outstandingLegalDocuments.isEmpty)
    }

    func testNotificationStoreOwnsPushRegistrationAndDeviceRevocation() async throws {
        let repository = DemoRepository()
        let service = TestPushNotificationService()
        let store = NotificationStore(
            repository: repository,
            notificationService: service,
            deviceID: "test-device"
        )
        let userID = UUID()
        repository.currentProfile.id = userID

        try await store.registerPushToken("token-value", userID: userID, environment: "sandbox")
        let registration = try XCTUnwrap(service.registrations.first)
        XCTAssertEqual(registration.userID, userID)
        XCTAssertEqual(registration.deviceID, "test-device")
        XCTAssertEqual(registration.token, "token-value")
        XCTAssertEqual(registration.environment, "sandbox")

        try await store.registerPushToken("wrong-account-token", userID: UUID(), environment: "sandbox")
        XCTAssertEqual(service.registrations.count, 1)

        let registrationError = LiftRankServiceError.server("Registration unavailable")
        service.registrationError = registrationError
        do {
            try await store.registerPushToken("retry-token", userID: userID, environment: "sandbox")
            XCTFail("Expected token registration failure to propagate")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, registrationError)
        }

        await store.revokeCurrentDevice()
        XCTAssertEqual(service.revokedDeviceIDs, ["test-device"])
    }

    @MainActor
    func testNotificationRefreshDoesNotRestorePreviousUsersResponse() async {
        let repository = DemoRepository()
        let notification = NotificationItem(
            id: UUID(), title: "Old account", message: "", kind: "Test",
            createdAt: .now, isRead: false
        )
        let service = GatedNotificationService(notifications: [notification])
        let store = NotificationStore(repository: repository, notificationService: service)
        let refresh = Task { await store.refreshProductionData() }

        while !service.requestStarted {
            await Task.yield()
        }
        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newNotification = NotificationItem(
            id: UUID(), title: "New account", message: "", kind: "Test",
            createdAt: .now, isRead: false
        )
        store.replaceNotifications([newNotification])
        service.release()
        await refresh.value

        XCTAssertEqual(store.notifications, [newNotification])
    }

    @MainActor
    func testNotificationRefreshFailureDoesNotClearNewUsersCache() async {
        let repository = DemoRepository()
        let oldNotification = NotificationItem(
            id: UUID(), title: "Old account", message: "", kind: "Test",
            createdAt: .now, isRead: false
        )
        repository.notifications = [oldNotification]
        let service = GatedNotificationService(notifications: [])
        service.shouldFail = true
        let store = NotificationStore(repository: repository, notificationService: service)
        let refresh = Task { await store.refreshProductionData() }

        while !service.requestStarted {
            await Task.yield()
        }
        let newUserID = UUID()
        repository.currentProfile.id = newUserID
        let newNotification = NotificationItem(
            id: UUID(), title: "New account", message: "", kind: "Test",
            createdAt: .now, isRead: false
        )
        store.replaceNotifications([newNotification])
        service.release()
        await refresh.value

        XCTAssertEqual(store.notifications, [newNotification])
    }

    func testNotificationReadAcknowledgementSurvivesOlderRefresh() async {
        let repository = DemoRepository()
        let notice = NotificationItem(id: UUID(), title: "Unread", message: "", kind: "Test", createdAt: .now, isRead: false)
        let service = GatedNotificationService(notifications: [notice])
        let store = NotificationStore(repository: repository, notificationService: service)
        store.replaceNotifications([notice])
        let staleRefresh = Task { await store.refreshProductionData() }
        while !service.requestStarted { await Task.yield() }

        await store.markRead(notice.id, generation: store.readyGeneration)
        service.release()
        await staleRefresh.value
        XCTAssertEqual(store.notifications.first?.isRead, true)
        XCTAssertFalse(store.isRefreshing)
    }

    func testNotificationSuspensionRejectsLateResponseAfterResume() async {
        let repository = DemoRepository()
        let notice = NotificationItem(id: UUID(), title: "Old preview", message: "", kind: "Test", createdAt: .now, isRead: false)
        let service = GatedNotificationService(notifications: [notice])
        let store = NotificationStore(repository: repository, notificationService: service)
        store.replaceNotifications([notice])
        let oldGeneration = store.readyGeneration
        let staleRefresh = Task { await store.refreshProductionData() }
        while !service.requestStarted { await Task.yield() }

        store.suspendPresentation()
        XCTAssertTrue(store.notifications.isEmpty)
        XCTAssertEqual(store.unreadCount, 0)
        store.resumePresentation()
        store.suspendPresentation()
        store.resumePresentation()
        service.release()
        await staleRefresh.value
        XCTAssertTrue(store.notifications.isEmpty)
        XCTAssertNil(store.currentNotification(id: notice.id, generation: oldGeneration))
    }

    func testInboxDoesNotExposeCachedRowsUntilAuthRetrySucceeds() async {
        let repository = DemoRepository()
        let notice = NotificationItem(id: UUID(), title: "Inbox alert", message: "", kind: "Test", createdAt: .now, isRead: false)
        repository.notifications = [notice]
        let notifications = TestPushNotificationService()
        notifications.items = [notice]
        let authentication = TestSessionAuthenticationService(session: AccountSession(userID: repository.currentProfile.id, email: nil, expiresAt: nil))
        authentication.restoreRequest = { throw LiftRankServiceError.networkUnavailable }
        let app = notificationTestState(repository: repository, gyms: MockGymService(repository: repository),
                                        notifications: notifications, authentication: authentication)
        await app.verifyRemotePresentation()
        while app.remotePresentationError == nil { await Task.yield() }
        XCTAssertNil(app.notificationStore.readyGeneration)
        XCTAssertTrue(app.notifications.isEmpty)
        XCTAssertEqual(app.unreadNotificationCount, 0)
        await app.notificationStore.markRead(notice.id, generation: nil)
        XCTAssertTrue(notifications.markedIDs.isEmpty)

        authentication.restoreRequest = nil
        await app.verifyRemotePresentation()
        while app.notifications.isEmpty { await Task.yield() }
        XCTAssertNotNil(app.notificationStore.readyGeneration)
        XCTAssertEqual(app.notifications, [notice])
        XCTAssertEqual(app.unreadNotificationCount, 1)
    }

    func testNotificationBatchAbandonsRemainingMarksOnAccountAndServiceChange() async {
        let repository = DemoRepository()
        let ownerA = repository.currentProfile.id
        let items = (1...2).map {
            NotificationItem(id: UUID(), title: "Notice \($0)", message: "", kind: "Test", createdAt: .now, isRead: false)
        }
        let oldService = GatedNotificationService(notifications: [])
        let newService = TestPushNotificationService()
        let store = NotificationStore(repository: repository, notificationService: oldService)
        store.replaceNotifications(items)
        let oldGeneration = store.readyGeneration
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        oldService.markRequest = {
            signalStart.yield()
            var iterator = released.makeAsyncIterator()
            _ = await iterator.next()
        }
        let staleMark = Task { await store.markAllRead(generation: oldGeneration) }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()

        repository.currentProfile.id = UUID()
        store.updateService(newService)
        XCTAssertTrue(store.notifications.isEmpty)
        repository.currentProfile.id = ownerA
        store.replaceNotifications(items)
        release.finish()
        await staleMark.value
        XCTAssertEqual(oldService.markedIDs, [items[0].id])
        XCTAssertEqual(store.unreadCount, 2)
        XCTAssertNil(store.currentNotification(id: items[0].id, generation: oldGeneration))
        await store.markRead(items[0].id, generation: oldGeneration)
        await store.markAllRead(generation: oldGeneration)
        XCTAssertTrue(newService.markedIDs.isEmpty)

        await store.markAllRead(generation: store.readyGeneration)
        XCTAssertEqual(newService.markedIDs, items.map(\.id))
        XCTAssertEqual(store.unreadCount, 0)
    }

    func testNotificationWithoutAServiceCannotFakeAReadReceipt() async {
        let store = NotificationStore(repository: DemoRepository())
        let item = NotificationItem(id: UUID(), title: "Unread", message: "", kind: "Test", createdAt: .now, isRead: false)
        store.replaceNotifications([item])
        await store.markRead(item.id, generation: store.readyGeneration)
        XCTAssertEqual(store.notifications, [item])
        XCTAssertEqual(store.unreadCount, 1)
        XCTAssertNotNil(store.markReadError)
    }

    func testNotificationReadUsesCapturedOwnerAndRequiresServerAcknowledgement() async throws {
        let ownerID = UUID()
        let notificationID = UUID()
        let wrongOwnerAckID = UUID()
        let wrongNotificationAckID = UUID()
        let otherOwnerID = UUID()
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "notification-wire-test"
        let activeSession = Session(
            accessToken: "offline-notification-owner-token", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-notification-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        try storage.store(key: storageKey, value: JSONEncoder().encode(activeSession))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://notification.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: storageKey,
                autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        var switchedSession = activeSession
        switchedSession.user.id = UUID()
        switchedSession.accessToken = "offline-new-owner-token"
        let switchedSessionData = try JSONEncoder().encode(switchedSession)
        let service = SupabaseNotificationService(client: client) { request in
            let url = try XCTUnwrap(request.url)
            let filters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(filters.contains { $0.name == "user_id" && $0.value?.lowercased() == "eq.\(ownerID.uuidString.lowercased())" })
            let id = filters.first(where: { $0.name == "id" })?.value?.lowercased()
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-notification-owner-token")
            let readAt = "2026-11-01T12:00:00.123456+00:00"
            let data: Data
            if id == nil {
                data = try JSONSerialization.data(withJSONObject: [ownerID, otherOwnerID].map { returnedOwner in
                    [
                        "id": UUID().uuidString, "user_id": returnedOwner.uuidString,
                        "title": "Notice", "body": "Example body", "kind": "Test",
                        "created_at": readAt, "destination": ["kind": "home"],
                    ] as [String: Any]
                })
            } else if id == "eq.\(wrongOwnerAckID.uuidString.lowercased())" || id == "eq.\(wrongNotificationAckID.uuidString.lowercased())" {
                XCTAssertEqual(request.httpMethod, "PATCH", "A mismatched acknowledgement should fail without a follow-up read")
                let row = id == "eq.\(wrongOwnerAckID.uuidString.lowercased())"
                    ? ["id": wrongOwnerAckID.uuidString, "user_id": otherOwnerID.uuidString, "read_at": readAt]
                    : ["id": UUID().uuidString, "user_id": ownerID.uuidString, "read_at": readAt]
                data = try JSONSerialization.data(withJSONObject: [row])
            } else if request.httpMethod == "PATCH" {
                XCTAssertTrue(filters.contains { $0.name == "read_at" && $0.value?.lowercased() == "is.null" })
                try storage.store(key: storageKey, value: switchedSessionData)
                data = Data("[]".utf8)
            } else if id == "eq.\(notificationID.uuidString.lowercased())" {
                data = Data("[{\"id\":\"\(notificationID)\",\"user_id\":\"\(ownerID)\",\"read_at\":\"\(readAt)\"}]".utf8)
            } else {
                data = Data("[]".utf8)
            }
            return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }

        try await service.markRead(notificationID: notificationID, ownerID: ownerID)
        XCTAssertEqual(client.auth.currentSession?.user.id, switchedSession.user.id)
        try storage.store(key: storageKey, value: JSONEncoder().encode(activeSession))
        do {
            _ = try await service.notifications(ownerID: ownerID)
            XCTFail("An inbox response containing another owner’s row must be withheld in full")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .permissionDenied)
        }
        for id in [wrongOwnerAckID, wrongNotificationAckID] {
            do {
                try await service.markRead(notificationID: id, ownerID: ownerID)
                XCTFail("A mismatched acknowledgement must not be treated as read")
            } catch let error as LiftRankServiceError {
                XCTAssertEqual(error, .permissionDenied)
            }
        }
        do {
            try await service.markRead(notificationID: UUID(), ownerID: ownerID)
            XCTFail("An unavailable notification must not be treated as read")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .server("This notification is no longer available."))
        }
    }


    func testSupabaseConfigurationRequiresExplicitEnvironment() {
        XCTAssertNil(SupabaseConfiguration.load(environment: [
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_SUPABASE_ANON_KEY": "public-key"
        ], bundle: Bundle(for: BackendFoundationTests.self)))
    }

    func testSupabaseConfigurationSeparatesHostedAndLocalEnvironments() throws {
        let staging = try XCTUnwrap(SupabaseConfiguration.load(environment: [
            "LIFTRANK_BACKEND_ENVIRONMENT": "staging",
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_SUPABASE_ANON_KEY": "sb_publishable_staging-key"
        ]))
        XCTAssertEqual(staging.environment, .staging)

        XCTAssertNil(SupabaseConfiguration.load(environment: [
            "LIFTRANK_BACKEND_ENVIRONMENT": "local",
            "LIFTRANK_SUPABASE_URL": "https://example.supabase.co",
            "LIFTRANK_SUPABASE_ANON_KEY": "sb_publishable_local-key"
        ]))
    }

    func testPasswordRecoveryCallbackPreservesNativePKCEAndRecoveryIntent() {
        XCTAssertEqual(
            SupabaseConfiguration.passwordRecoveryCallbackURL.absoluteString,
            "liftrank://auth-callback?type=recovery"
        )
    }

    func testRecoveryCallbackShowsPasswordFormBeforeProfileLoading() async {
        let auth = TestAuthenticationService(session: session)
        let state = makeState(authentication: auth, onboardingCompleted: true)
        let url = URL(string: "liftrank://auth-callback?type=recovery&code=test-code")!

        await state.handleAuthCallback(url)

        XCTAssertEqual(auth.callbackURLs, [url])
        XCTAssertTrue(state.showingPasswordUpdate)
        XCTAssertEqual(state.accountSession?.userID, session.userID)
        XCTAssertNotEqual(state.accountStatus, .authenticated)
        await state.updatePassword("new-password-123")
        XCTAssertEqual(auth.updatedPasswords, ["new-password-123"])
        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertEqual(state.accountStatus, .authenticated)
    }

    func testRecoverySucceedsWhenProfileServiceIsUnavailable() async {
        let auth = TestAuthenticationService(session: session)
        let state = makeState(authentication: auth, onboardingCompleted: true,
                              profileError: LiftRankServiceError.networkUnavailable)
        await state.handleAuthCallback(URL(string: "liftrank://auth-callback?type=recovery&code=test")!)
        XCTAssertTrue(state.showingPasswordUpdate)
        XCTAssertNil(state.accountMessage)
        await state.updatePassword("new-password-123")
        XCTAssertEqual(auth.updatedPasswords, ["new-password-123"])
        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertTrue(state.accountMessage?.hasPrefix("Your password has been updated") == true)
    }

    func testRecoveryRejectsExpiredCallbackAndDoesNotUseExistingSession() async {
        let auth = TestAuthenticationService(session: session)
        auth.callbackError = LiftRankServiceError.sessionExpired
        let state = makeState(authentication: auth, onboardingCompleted: true)
        await state.restoreAccount()

        await state.handleAuthCallback(URL(string: "liftrank://auth-callback?type=recovery&code=expired")!)

        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertNotNil(state.accountMessage)
        XCTAssertTrue(auth.updatedPasswords.isEmpty)
    }

    func testFailedAuthCallbackDuringStartupOffersRetryAndPreservesDraft() async throws {
        let auth = TestAuthenticationService(session: session)
        auth.callbackError = LiftRankServiceError.sessionExpired
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let cachedSession = session
        auth.restoreRequest = {
            signalStart.yield()
            var iterator = released.makeAsyncIterator()
            _ = await iterator.next()
            return cachedSession
        }
        let state = makeState(authentication: auth, onboardingCompleted: true)
        state.repository.currentProfile.id = session.userID
        XCTAssertTrue(state.startFreestyleWorkoutInstance())
        let draftID = try XCTUnwrap(state.activeWorkout?.id)
        state.persistLocalWorkoutSnapshot()

        let starting = Task { await state.restoreAccount() }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let expiredLink = try XCTUnwrap(URL(string: "liftrank://auth-callback?type=recovery&code=expired"))
        await state.handleAuthCallback(expiredLink)
        XCTAssertEqual(state.accountStatus, .failure("Your session expired. Please sign in again."))
        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertNil(state.accountSession)
        release.finish()
        await starting.value
        XCTAssertEqual(state.accountStatus, .failure("Your session expired. Please sign in again."))
        XCTAssertEqual(state.activeWorkout?.id, draftID)

        auth.restoreRequest = nil
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .authenticated)
        XCTAssertEqual(state.activeWorkout?.id, draftID)
    }

    func testRecoveryUpdateFailureKeepsFormAndCancellationSignsOut() async {
        let auth = TestAuthenticationService(session: session)
        auth.passwordError = LiftRankServiceError.sessionExpired
        let state = makeState(authentication: auth, onboardingCompleted: true)
        await state.handleAuthCallback(URL(string: "liftrank://auth-callback?type=recovery&code=test")!)
        await state.updatePassword("short")
        XCTAssertTrue(auth.updatedPasswords.isEmpty)
        await state.updatePassword("new-password-123")
        XCTAssertTrue(state.showingPasswordUpdate)
        XCTAssertNotNil(state.accountMessage)
        await state.signOutAccount()
        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertNil(state.accountSession)
    }

    func testOrdinaryAuthCallbackDoesNotShowPasswordForm() async {
        let state = makeState(session: session, onboardingCompleted: true)
        await state.handleAuthCallback(URL(string: "liftrank://auth-callback?code=signup")!)
        XCTAssertFalse(state.showingPasswordUpdate)
        XCTAssertEqual(state.accountStatus, .authenticated)
    }

    func testAuthenticatedProfileRejectsUnrecognizedPrivacyInsteadOfMakingItPublic() async throws {
        let ownerID = UUID()
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "privacy-contract-test"
        try storage.store(key: storageKey, value: JSONEncoder().encode(Session(
            accessToken: "offline-privacy-owner", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-privacy-refresh",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated", createdAt: .now, updatedAt: .now)
        )))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://privacy.example.test")), supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(storage: storage, storageKey: storageKey,
                                                      autoRefreshToken: false, emitLocalSessionAsInitialSession: true))
        )
        let profileData = try JSONSerialization.data(withJSONObject: [
            "id": ownerID.uuidString, "username": "privacy_owner", "display_name": "Privacy Owner",
            "bio": "", "onboarding_completed": true
        ])
        let detailsData = try JSONSerialization.data(withJSONObject: ["user_id": ownerID.uuidString, "preferred_unit": "lb"])
        let audiences = ["profile_audience", "age_band_audience", "division_audience", "bodyweight_audience",
                         "location_audience", "gym_audience", "friend_list_audience", "workout_stats_audience"]
        for unsupportedField in [nil] + (audiences + ["show_lift_videos"]).map(Optional.some) {
            var privacy: [String: Any] = ["user_id": ownerID.uuidString, "show_lift_videos": false]
            for field in audiences { privacy[field] = "private" }
            if let unsupportedField {
                if unsupportedField == "show_lift_videos" { privacy.removeValue(forKey: unsupportedField) }
                else { privacy[unsupportedField] = "future_audience" }
            }
            let privacyData = try JSONSerialization.data(withJSONObject: privacy)
            let service = SupabaseProfileService(client: client) { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer offline-privacy-owner")
                let url = try XCTUnwrap(request.url)
                let data: Data
                switch url.lastPathComponent {
                case "profiles": data = profileData
                case "profile_private_details": data = detailsData
                case "profile_privacy": data = privacyData
                default: throw LiftRankServiceError.server("Unexpected profile request")
                }
                return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            }
            do {
                let profile = try await service.authenticatedProfile()
                XCTAssertNil(unsupportedField, "Unsupported server settings must not produce an editable public fallback.")
                XCTAssertEqual(profile.privacy.profileAudience, .privateProfile)
                XCTAssertFalse(profile.privacy.showLiftVideos)
            } catch let error as LiftRankServiceError {
                XCTAssertNotNil(unsupportedField)
                XCTAssertEqual(error, .server("Your privacy settings could not be loaded. Update the app or try again."))
            }
        }
    }

    func testSupabaseProfileMapperDoesNotInheritSeededDemoIdentity() {
        let userID = UUID()
        let remote = AuthenticatedProfile(
            id: userID,
            username: "remote_lifter",
            displayName: "Remote Lifter",
            bio: "",
            avatarPath: "avatars/remote.jpg",
            onboardingCompleted: true,
            preferredUnit: .kilograms,
            birthDate: nil,
            sexCategory: .female,
            heightCentimeters: 170,
            city: "Austin",
            region: "Texas",
            countryCode: "US",
            cityID: userID,
            yearsExperience: 4,
            experienceLevel: .intermediate,
            privacy: ProfilePrivacySettings(bodyweightAudience: .privateProfile, showLiftVideos: false)
        )

        let profile = SupabaseProfileMapper.authenticated(remote)

        XCTAssertEqual(profile.id, userID)
        XCTAssertEqual(profile.username, "remote_lifter")
        XCTAssertEqual(profile.displayName, "Remote Lifter")
        XCTAssertEqual(profile.avatarPath, "avatars/remote.jpg")
        XCTAssertEqual(profile.bodyweightPounds, 0)
        XCTAssertEqual(profile.cityID, userID)
        XCTAssertEqual(profile.city, "Austin")
        XCTAssertEqual(profile.state, "Texas")
        XCTAssertEqual(profile.ageGroup, "Hidden")
        XCTAssertEqual(profile.primaryGymName, "No primary gym")
        XCTAssertNotEqual(profile.primaryGymID, MockData.demoProfile.primaryGymID)
        XCTAssertNotEqual(profile.username, MockData.demoProfile.username)
        XCTAssertTrue(profile.hideBodyweight)
        XCTAssertTrue(profile.hideGym)
        XCTAssertTrue(profile.hideLiftVideos)
    }

    func testLeaderboardProfileMapperUsesOnlyRemoteCardAndLiftContext() {
        let userID = UUID()
        let liftGymID = UUID()
        let card = PublicProfileCard(
            id: userID,
            username: "ranked_lifter",
            displayName: "Ranked Lifter",
            bio: "",
            avatarPath: nil,
            ageBand: nil,
            sexCategory: nil,
            city: nil,
            region: nil,
            countryCode: nil,
            primaryGymID: nil,
            primaryGymName: nil,
            bodyweightPounds: nil,
            bodyweightLastUpdatedAt: nil
        )

        let profile = SupabaseProfileMapper.leaderboard(
            card: card,
            bodyweightPounds: 198,
            fallbackGymID: liftGymID,
            bodyweightVisible: false
        )

        XCTAssertEqual(profile.id, userID)
        XCTAssertEqual(profile.primaryGymID, liftGymID)
        XCTAssertEqual(profile.primaryGymName, "Gym hidden")
        XCTAssertEqual(profile.bodyweightPounds, 198)
        XCTAssertEqual(profile.ageGroup, "Hidden")
        XCTAssertTrue(profile.hideBodyweight)
        XCTAssertTrue(profile.hideCity)
        XCTAssertTrue(profile.hideGym)
        XCTAssertNotEqual(profile.username, MockData.demoProfile.username)
    }

    func testUnavailableAccountDataServicesFailExplicitly() async {
        let service = UnavailableAccountDataService()

        do {
            _ = try await service.currentProfile()
            XCTFail("Expected profile access to fail without backend configuration")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .configurationMissing)
        }

        do {
            _ = try await service.gyms()
            XCTFail("Expected gym access to fail without backend configuration")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .configurationMissing)
        }

        do {
            _ = try await service.activeExercises()
            XCTFail("Expected exercise access to fail without backend configuration")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .configurationMissing)
        }
    }

    func testMissingConfigurationRoutesToConfigurationRequired() async {
        let repository = DemoRepository()
        let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: UnconfiguredAuthenticationService(repository: repository),
            profile: MockProfileService(repository: repository),
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService()
        ))
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .configurationRequired)
    }

    func testMissingSessionRoutesToSignedOut() async {
        let state = makeState(session: nil, onboardingCompleted: false)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .signedOut)
    }

    func testFirstTimeSessionRoutesToOnboarding() async {
        let state = makeState(session: session, onboardingCompleted: false)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .needsOnboarding)
        XCTAssertEqual(state.currentProfile.id, session.userID)
    }

    func testCompletedSessionRoutesToApplication() async {
        let state = makeState(session: session, onboardingCompleted: true)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .authenticated)
    }

    func testOnboardingStartingLiftRejectsMissingOrNonpositiveWeight() {
        XCTAssertNil(OnboardingStartingLift(exerciseID: "bench", weight: nil))
        XCTAssertNil(OnboardingStartingLift(exerciseID: "bench", weight: 0))
        XCTAssertNil(OnboardingStartingLift(exerciseID: "bench", weight: -1))
        XCTAssertEqual(
            OnboardingStartingLift(exerciseID: "bench", weight: 225),
            OnboardingStartingLift(exerciseID: "bench", weight: 225)
        )
    }

    func testOnboardingStartingLiftsDefaultToPrivateAndRetryWithoutDuplicates() async throws {
        try await checkStartingLiftVisibility()
    }

    func testOnboardingStartingLiftsHonorExplicitPublicChoiceAndRetryWithoutDuplicates() async throws {
        try await checkStartingLiftVisibility(.publicLift)
    }

    private func checkStartingLiftVisibility(_ visibility: LiftVisibility? = nil) async throws {
        let state = makeState(session: session, onboardingCompleted: false, includesLiftService: true)
        await state.restoreAccount()
        let startingLifts = [
            OnboardingStartingLift(exerciseID: "bench", weight: 225),
            OnboardingStartingLift(exerciseID: "squat", weight: 315),
            OnboardingStartingLift(exerciseID: "deadlift", weight: 405),
            OnboardingStartingLift(exerciseID: "press", weight: 135)
        ].compactMap { $0 }

        for _ in 0..<2 {
            if let visibility {
                try await state.saveOnboardingStartingLifts(
                    startingLifts, unit: .pounds, bodyweightPounds: 187, gymID: nil, visibility: visibility
                )
            } else {
                try await state.saveOnboardingStartingLifts(
                    startingLifts, unit: .pounds, bodyweightPounds: 187, gymID: nil
                )
            }
        }

        let saved = state.currentUserLifts.filter { $0.caption.hasPrefix("Starting lift from onboarding:") }
        XCTAssertEqual(saved.count, 4)
        XCTAssertEqual(
            Set(saved.map(\.exerciseID)),
            Set(["barbell-bench-press", "back-squat", "conventional-deadlift", "standing-barbell-overhead-press"])
        )
        XCTAssertTrue(saved.allSatisfy { $0.visibility == (visibility ?? .privateLift) })
        XCTAssertTrue(saved.allSatisfy { $0.verificationStatus == .selfReported })
        XCTAssertTrue(saved.allSatisfy { $0.evidenceStatus == .selfReported })
        XCTAssertTrue(saved.allSatisfy { $0.moderationStatus == .clear })
        XCTAssertTrue(saved.allSatisfy { $0.repetitions == 1 && $0.isActualOneRepMax })
        XCTAssertTrue(saved.allSatisfy { $0.bodyweightAtLift == 187 })
    }

    func testCompletedSessionRequiresCurrentLegalAcceptance() async {
        let state = makeState(session: session, onboardingCompleted: true, hasCurrentLegalAcceptance: false)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .needsLegalAcceptance)
        XCTAssertEqual(Set(state.outstandingLegalDocuments.map(\.kind)), Set(LegalDocumentKind.allCases))
    }

    func testExpiredSessionIsRedactedAndReturnsSignedOut() async {
        let auth = TestAuthenticationService(session: nil, restoreError: LiftRankServiceError.sessionExpired)
        let state = makeState(authentication: auth, onboardingCompleted: true)
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertFalse((state.accountMessage ?? "").lowercased().contains("token"))
    }

    func testAccountLaunchRestoresTrainingWhilePlanSyncIsPending() async throws {
        for hasCache in [false, true] {
            let repository = DemoRepository()
            let remoteRepository = DemoRepository()
            var profile = MockData.demoProfile
            profile.id = UUID()
            remoteRepository.currentProfile = profile
            let plan = WorkoutPlan(id: UUID(), name: "Saved program", createdAt: .now)
            let payload = try JSONEncoder().encode(WorkoutPlanSyncPayload(
                plan: plan, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
            ))
            let document = WorkoutPlanDocument(
                id: plan.id, ownerID: profile.id, revision: 1,
                name: plan.name, payload: payload, updatedAt: .now
            )
            let workoutID = UUID()
            let exercise = WorkoutExerciseSnapshot(
                id: UUID(), sourcePrescriptionID: nil, exerciseID: "barbell_bench_press",
                exerciseName: "Bench Press", bodyPart: "Chest", equipment: "Barbell",
                targetSets: 1, targetReps: "5", restSeconds: 90, order: 0, notes: "", rankingExerciseID: nil
            )
            let set = WorkoutSetLog(
                id: UUID(), prescriptionID: exercise.id, performedAt: .now, setNumber: 1,
                weight: 60, reps: 5, rpe: nil, isWarmup: false, isComplete: true,
                workoutID: workoutID, recordedUnit: .kilograms, completionSource: .manual
            )
            let workout = CompletedWorkout(
                id: workoutID, source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
                name: "Saved workout", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
                completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
                bodyweight: nil, unit: .kilograms, exercises: [exercise], sets: [set], linkedSubmissionIDs: []
            )
            let snapshot = CompletedWorkoutSnapshot(
                id: workout.id, ownerID: profile.id,
                payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
            )
            if hasCache {
                repository.currentProfile = profile
                repository.workoutPlans = [plan]
                repository.workoutPlanSyncRevisions[plan.id] = 1
                repository.workoutPlanLastSyncedPayloads[plan.id] = payload
                repository.completedWorkouts = [workout]
                repository.refreshAchievementUnlocks()
            }
            let sync = GatedWorkoutPlanSyncService(documents: [document], snapshots: [snapshot])
            let legal = TestSessionLegalAcceptanceService(userID: profile.id)
            try await legal.accept(documents: LegalDocument.current)
            let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
                authentication: TestSessionAuthenticationService(session: AccountSession(
                    userID: profile.id, email: "startup@example.test", expiresAt: .now.addingTimeInterval(3_600)
                )),
                profile: MockProfileService(repository: remoteRepository),
                gyms: MockGymService(repository: repository),
                gymMemberships: MockGymMembershipService(repository: repository),
                exercises: MockExerciseCatalogService(), workoutSync: sync, legalAcceptances: legal
            ))
            let restore = Task { await state.restoreAccount() }
            let deadline = Date.now.addingTimeInterval(5)
            while (!sync.requestStarted || !sync.historyRequestStarted || repository.completedWorkouts.isEmpty),
                  Date.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(state.accountStatus, .authenticated)
            XCTAssertTrue(sync.requestStarted)
            XCTAssertTrue(state.isLoadingInitialTrainingData)
            XCTAssertTrue(sync.historyRequestStarted, "History must load without waiting for plans or a foreground event")
            XCTAssertEqual(repository.completedWorkouts.map(\.id), [workout.id])
            XCTAssertTrue(repository.achievementUnlocks.contains { $0.title == "First Workout" })
            if hasCache {
                XCTAssertEqual(state.selectedWorkoutPlanID, plan.id, "Cached program must be selected before its server refresh finishes")
            }
            sync.release()
            await restore.value
            let planDeadline = Date.now.addingTimeInterval(5)
            while state.isLoadingInitialTrainingData, Date.now < planDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(state.selectedWorkoutPlanID, plan.id)
            XCTAssertEqual(state.workoutSyncStore.planSyncState, .synced)
            XCTAssertFalse(state.isLoadingInitialTrainingData)
            await state.signOutAccount()
        }
    }

    func testFailedProfileLoadDoesNotEraseTrainingBeforeMatchingOwner() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let userID = UUID()
        let session = AccountSession(userID: userID, email: "restore-failure@example.test", expiresAt: .now.addingTimeInterval(3_600))
        let profileService = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "restore_failure", displayName: "Restore Failure", bio: "", avatarPath: nil,
            onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil, sexCategory: .male,
            heightCentimeters: nil, city: nil, region: nil, countryCode: "US", yearsExperience: nil,
            experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        profileService.authenticatedProfileError = LiftRankServiceError.server("Profile unavailable")
        let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: session),
            profile: profileService,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))

        XCTAssertTrue(state.startFreestyleWorkoutInstance())
        let localDraft = try XCTUnwrap(state.activeWorkout?.id)
        state.persistLocalWorkoutSnapshot()

        await state.restoreAccount()

        XCTAssertEqual(state.accountStatus, .failure("Profile unavailable"))
        XCTAssertNil(state.accountSession)
        XCTAssertEqual(state.activeWorkout?.id, localDraft)
        XCTAssertEqual(persistence.snapshot?.activeWorkout?.id, localDraft)
    }

    func testStartupVerificationFailurePreservesSavedDraftAndCanRetry() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        repository.currentProfile.id = session.userID
        let authentication = TestSessionAuthenticationService(session: session)
        authentication.restoreRequest = { throw LiftRankServiceError.networkUnavailable }
        let profileService = TestProfileService(profile: AuthenticatedProfile(
            id: session.userID, username: "saved_lifter", displayName: "Saved Lifter", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds, birthDate: nil,
            sexCategory: .male, heightCentimeters: nil, city: nil, region: nil, countryCode: nil,
            yearsExperience: nil, experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: authentication, profile: profileService,
            gyms: MockGymService(repository: repository), gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestLegalAcceptanceService(userID: session.userID, accepted: true)
        ))
        XCTAssertTrue(state.startFreestyleWorkoutInstance())
        let draftID = try XCTUnwrap(state.activeWorkout?.id)
        state.persistLocalWorkoutSnapshot()

        await state.restoreAccount()
        guard case .failure = state.accountStatus else { return XCTFail("Expected retryable restore failure") }
        XCTAssertNil(state.accountSession)
        XCTAssertEqual(persistence.snapshot?.activeWorkout?.id, draftID)
        XCTAssertEqual(authentication.signOutCount, 0)

        authentication.restoreRequest = nil
        await state.restoreAccount()
        XCTAssertEqual(state.accountStatus, .authenticated)
        XCTAssertEqual(state.accountSession, session)
        XCTAssertEqual(state.activeWorkout?.id, draftID)
        XCTAssertEqual(persistence.snapshot?.activeWorkout?.id, draftID)
    }

    func testDelayedAuthenticatedProfileLoadCannotRestoreSignedOutAccount() async {
        let repository = DemoRepository()
        let userID = UUID()
        let restoredSession = AccountSession(
            userID: userID,
            email: "delayed-restore@example.test",
            expiresAt: .now.addingTimeInterval(3_600)
        )
        let profileService = TestProfileService(profile: AuthenticatedProfile(
            id: userID, username: "delayed_restore", displayName: "Delayed Restore", bio: "",
            avatarPath: nil, onboardingCompleted: true, preferredUnit: .pounds,
            birthDate: nil, sexCategory: .male, heightCentimeters: nil, city: nil,
            region: nil, countryCode: "US", yearsExperience: nil,
            experienceLevel: .beginner, privacy: ProfilePrivacySettings()
        ))
        profileService.holdAuthenticatedProfile = true
        let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestSessionAuthenticationService(session: restoredSession),
            profile: profileService,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            legalAcceptances: TestSessionLegalAcceptanceService(userID: userID)
        ))

        let restore = Task { await state.restoreAccount() }
        while !profileService.authenticatedProfileStarted { await Task.yield() }
        await state.signOutAccount()
        profileService.releaseAuthenticatedProfile()
        await restore.value

        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertNil(state.accountSession)
        XCTAssertNotEqual(state.currentProfile.id, userID)
        XCTAssertFalse(state.profiles.contains { $0.id == userID })
    }

    func testExplicitDemoSelectionIsIsolated() async {
        let state = makeState(session: nil, onboardingCompleted: false)
        await state.restoreAccount()
        XCTAssertFalse(state.serviceContainer.lifts is MockLiftService)
        await state.enterDemoMode()
        XCTAssertEqual(state.accountStatus, .demo)
        XCTAssertTrue(state.isDemoMode)
        XCTAssertNil(state.accountSession)
        XCTAssertEqual(state.currentProfile.id, MockData.demoUserID)
        XCTAssertTrue(state.serviceContainer.lifts is MockLiftService)
        state.repository.notifications = [NotificationItem(
            id: UUID(), title: "Demo notification", message: "", kind: "Test", createdAt: .now, isRead: false
        )]
        state.repository.completedWorkouts = [CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Private demo workout", dayLabel: "Monday", startedAt: .now,
            completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )]

        await state.signOutAccount()
        XCTAssertEqual(state.accountStatus, .signedOut)
        XCTAssertFalse(state.serviceContainer.lifts is MockLiftService)
        XCTAssertTrue(state.repository.notifications.isEmpty)
        XCTAssertTrue(state.repository.completedWorkouts.isEmpty)
        XCTAssertNil(state.repository.activeWorkout)
    }

    func testMockSocialServicePersistsBlockRelationships() async throws {
        let repository = DemoRepository()
        let service = MockSocialService(repository: repository)
        let otherUserID = UUID()

        try await service.block(userID: otherUserID)
        let blockedIDs = try await service.blocks().map(\.blockedID)
        XCTAssertEqual(blockedIDs, [otherUserID])

        try await service.unblock(userID: otherUserID)
        let remainingBlocks = try await service.blocks()
        XCTAssertTrue(remainingBlocks.isEmpty)
    }

    @MainActor
    func testAccountSocialStoreDoesNotApplyPreviousUsersBlockResponse() async throws {
        let repository = DemoRepository()
        let profileStore = ProfileStore(repository: repository)
        let blockedID = UUID()
        let socialService = GatedBlockService(blockedID: blockedID)
        let store = AccountSocialStore(
            repository: repository,
            profileStore: profileStore,
            gymService: MockGymService(repository: repository),
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: socialService
        )

        let update = Task { try? await store.setBlocked(blockedID, blocked: true) }
        while !socialService.requestStarted {
            await Task.yield()
        }

        repository.currentProfile.id = UUID()
        let newGym = Gym(
            id: UUID(), name: "New account gym", city: "Miami", state: "Florida",
            memberCount: 1, verifiedLiftCount: 0
        )
        profileStore.replaceGymDirectory([newGym], memberships: [])
        socialService.release()
        await update.value

        XCTAssertTrue(store.blocks.isEmpty)
        XCTAssertEqual(profileStore.gyms, [newGym])
    }

    @MainActor
    func testAccountSocialStoreClearsPreviousUsersBlocksWhenRefreshFailsAfterAccountChange() async {
        let repository = DemoRepository()
        let profileStore = ProfileStore(repository: repository)
        let socialService = GatedFailingBlocksService()
        let store = AccountSocialStore(
            repository: repository,
            profileStore: profileStore,
            gymService: MockGymService(repository: repository),
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: socialService
        )
        await store.refreshBlocks()
        XCTAssertFalse(store.blocks.isEmpty)
        socialService.shouldGate = true

        let refresh = Task { await store.refreshBlocks() }
        while !socialService.requestStarted {
            await Task.yield()
        }

        repository.currentProfile.id = UUID()
        store.clear()
        socialService.releaseWithFailure()
        await refresh.value

        XCTAssertTrue(store.blocks.isEmpty)
    }

    @MainActor
    func testAthleteSearchDoesNotMergePreviousUsersResponse() async throws {
        let repository = DemoRepository()
        let searchResultID = UUID()
        let socialService = GatedAthleteSearchService(card: PublicProfileCard(
            id: searchResultID,
            username: "search_result",
            displayName: "Search Result",
            bio: "",
            avatarPath: nil,
            ageBand: nil,
            sexCategory: .male,
            city: nil,
            region: nil,
            countryCode: nil,
            primaryGymID: nil,
            primaryGymName: nil,
            bodyweightPounds: nil,
            bodyweightLastUpdatedAt: nil
        ))
        let state = AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: TestAuthenticationService(session: AccountSession(
                userID: repository.currentProfile.id,
                email: "search@example.test",
                expiresAt: .now.addingTimeInterval(3600)
            )),
            profile: MockProfileService(repository: repository),
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            social: socialService
        ))

        let search = Task { await state.searchAthletes("search") }
        while !socialService.requestStarted {
            await Task.yield()
        }

        repository.currentProfile.id = UUID()
        socialService.release()
        let results = await search.value

        XCTAssertTrue(results.isEmpty)
        XCTAssertNil(state.profileStore.profile(id: searchResultID))
    }

    @MainActor
    func testAccountSocialStorePreservesCachedBlocksWhenRefreshFails() async throws {
        let repository = DemoRepository()
        let profileStore = ProfileStore(repository: repository)
        let socialService = MockSocialService(repository: repository)
        let store = AccountSocialStore(
            repository: repository,
            profileStore: profileStore,
            gymService: MockGymService(repository: repository),
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: socialService
        )
        let blockedID = UUID()
        try await socialService.block(userID: blockedID)
        await store.refreshBlocks()
        XCTAssertTrue(store.isBlocked(blockedID))

        socialService.shouldFailBlocksFetch = true
        await store.refreshBlocks()

        XCTAssertTrue(store.isBlocked(blockedID))

        let newlyBlockedID = UUID()
        try await store.setBlocked(newlyBlockedID, blocked: true)
        XCTAssertTrue(store.isBlocked(newlyBlockedID), "A successful block should remain cached if the follow-up list refresh fails")

        repository.currentProfile.id = UUID()
        await store.refreshBlocks()

        XCTAssertFalse(store.isBlocked(blockedID))
    }

    @MainActor
    func testAccountSocialStoreUpdatesBlockCacheWhenPostMutationRefreshFails() async throws {
        let repository = DemoRepository()
        let socialService = MockSocialService(repository: repository)
        let store = AccountSocialStore(
            repository: repository,
            profileStore: ProfileStore(repository: repository),
            gymService: MockGymService(repository: repository),
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: socialService
        )
        let blockedID = UUID()
        socialService.shouldFailBlocksFetch = true

        try await store.setBlocked(blockedID, blocked: true)
        XCTAssertTrue(store.isBlocked(blockedID))

        try await store.setBlocked(blockedID, blocked: false)
        XCTAssertFalse(store.isBlocked(blockedID))
    }

    @MainActor
    func testAccountSocialStoreClearsPreviousUsersGymCacheBeforeRefresh() async throws {
        let repository = DemoRepository()
        let gym = Gym(id: UUID(), name: "Private Gym", city: "Austin", state: "Texas", memberCount: 1, verifiedLiftCount: 0)
        repository.gyms = [gym]
        repository.joinedGymIDs = [gym.id]
        repository.currentProfile.primaryGymID = gym.id
        repository.currentProfile.primaryGymName = gym.name
        repository.gymRequests = [GymRequest(
            id: UUID(), name: "Private request", city: "Austin", state: "Texas",
            createdBy: repository.currentProfile.id, status: "Pending", createdAt: .now
        )]
        let profileStore = ProfileStore(repository: repository)
        let store = AccountSocialStore(
            repository: repository,
            profileStore: profileStore,
            gymService: FailingGymService(),
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: MockSocialService(repository: repository)
        )

        repository.currentProfile.id = UUID()
        do {
            try await store.refreshDirectoryAndRelationships()
            XCTFail("Expected the gym refresh to fail")
        } catch { }

        XCTAssertTrue(profileStore.gyms.isEmpty)
        XCTAssertTrue(profileStore.joinedGymIDs.isEmpty)
        XCTAssertFalse(profileStore.joinedGymIDs.contains(profileStore.currentProfile.primaryGymID))
        XCTAssertTrue(profileStore.currentProfile.primaryGymName.isEmpty)
        XCTAssertTrue(store.gymMemberships.isEmpty)
        XCTAssertTrue(repository.gymRequests.isEmpty)
    }

    @MainActor
    func testProfileStoreClearsStalePrimaryGymWhenRefreshHasNoPrimary() {
        let repository = DemoRepository()
        let oldGym = Gym(
            id: UUID(), name: "Old Gym", city: "Austin", state: "Texas",
            memberCount: 1, verifiedLiftCount: 0
        )
        repository.gyms = [oldGym]
        repository.joinedGymIDs = [oldGym.id]
        repository.currentProfile.primaryGymID = oldGym.id
        repository.currentProfile.primaryGymName = oldGym.name

        let profileStore = ProfileStore(repository: repository)
        profileStore.replaceGymDirectory([oldGym], memberships: [])

        XCTAssertTrue(profileStore.joinedGymIDs.isEmpty)
        XCTAssertTrue(profileStore.currentProfile.primaryGymName.isEmpty)
        XCTAssertFalse(profileStore.isPrimaryGym(oldGym.id))
    }

    @MainActor
    func testAccountSocialStoreDoesNotApplyPreviousUsersGymResponse() async throws {
        let repository = DemoRepository()
        let oldGym = Gym(id: UUID(), name: "Old Gym", city: "Austin", state: "Texas", memberCount: 1, verifiedLiftCount: 0)
        repository.gyms = [oldGym]
        let profileStore = ProfileStore(repository: repository)
        profileStore.replaceGymDirectory([oldGym], memberships: [])
        let gymService = GatedGymService(gym: Gym(
            id: UUID(), name: "New Gym", city: "Denver", state: "Colorado", memberCount: 1, verifiedLiftCount: 0
        ))
        let store = AccountSocialStore(
            repository: repository,
            profileStore: profileStore,
            gymService: gymService,
            gymMembershipService: MockGymMembershipService(repository: repository),
            profileService: MockProfileService(repository: repository),
            socialService: MockSocialService(repository: repository)
        )
        let refresh = Task { try? await store.refreshDirectoryAndRelationships() }

        while !gymService.requestStarted {
            await Task.yield()
        }
        repository.currentProfile.id = UUID()
        let newGym = Gym(
            id: UUID(), name: "New account gym", city: "Miami", state: "Florida",
            memberCount: 1, verifiedLiftCount: 0
        )
        profileStore.replaceGymDirectory([newGym], memberships: [])
        gymService.release()
        await refresh.value

        XCTAssertEqual(profileStore.gyms, [newGym])
        XCTAssertTrue(store.gymMemberships.isEmpty)
    }

    @MainActor
    func testGymRequestPersistsInLocalWorkoutSnapshot() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let appState = AppState(repository: repository)

        appState.requestGym(name: "  New Gym  ", city: "Austin", state: "Texas", note: "Please verify")
        try await Task.sleep(for: .milliseconds(1_200))

        XCTAssertEqual(persistence.loadSnapshot()?.gymRequests?.first?.name, "New Gym")
        XCTAssertEqual(persistence.loadSnapshot()?.gymRequests?.first?.createdBy, repository.currentProfile.id)
    }

    @MainActor
    func testSwiftDataWorkoutResetDeletesSnapshotsAndLegacyRecords() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self,
            configurations: configuration
        )
        let context = container.mainContext
        context.insert(PersistentLiftRecord(
            id: UUID(), exerciseID: "barbell_bench_press", exerciseName: "Bench Press",
            weight: 225, repetitions: 5, performedAt: .now
        ))
        context.insert(PersistentSettings())
        context.insert(PersistentWorkoutRecord(
            id: UUID(), exercise: "Bench Press", workout: "Private", weight: 225,
            reps: 5, rpe: 8, performedAt: .now
        ))
        context.insert(PersistentWorkoutState(schemaVersion: WorkoutPersistenceSnapshot.currentVersion, payload: Data()))
        try context.save()

        SwiftDataWorkoutPersistenceStore(context: context).reset()

        XCTAssertTrue(try context.fetch(FetchDescriptor<PersistentWorkoutRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PersistentWorkoutState>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PersistentLiftRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PersistentSettings>()).isEmpty)
    }

    @MainActor
    func testUnreadableSwiftDataWorkoutSnapshotIsPreservedAndAbsentSnapshotInitializes() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self,
            configurations: configuration
        )
        let context = container.mainContext
        let unreadablePayload = Data("unreadable workout data".utf8)
        let record = PersistentWorkoutState(
            schemaVersion: WorkoutPersistenceSnapshot.currentVersion,
            payload: unreadablePayload
        )
        context.insert(record)
        try context.save()

        let persistence = SwiftDataWorkoutPersistenceStore(context: context)
        _ = DemoRepository(workoutPersistenceStore: persistence)

        XCTAssertNotNil(persistence.loadError)
        XCTAssertEqual(try XCTUnwrap(context.fetch(FetchDescriptor<PersistentWorkoutState>()).first).payload, unreadablePayload)

        let emptyContainer = try ModelContainer(
            for: PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self,
            configurations: configuration
        )
        let emptyContext = emptyContainer.mainContext
        let emptyPersistence = SwiftDataWorkoutPersistenceStore(context: emptyContext)
        _ = DemoRepository(workoutPersistenceStore: emptyPersistence)

        XCTAssertNil(emptyPersistence.loadError)
        XCTAssertNotNil(emptyPersistence.loadSnapshot())
        XCTAssertEqual(try emptyContext.fetch(FetchDescriptor<PersistentWorkoutState>()).count, 1)
    }

    @MainActor
    func testSwiftDataWorkoutStoreMigratesLegacyJSONAndSkipsIdenticalWrites() throws {
        let bootstrap = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: bootstrap)
        let snapshot = try XCTUnwrap(bootstrap.snapshot)
        let legacyPayload = try JSONEncoder().encode(snapshot)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self,
            configurations: configuration
        )
        let context = container.mainContext
        context.insert(PersistentWorkoutState(schemaVersion: snapshot.schemaVersion, payload: legacyPayload))
        try context.save()
        let store = SwiftDataWorkoutPersistenceStore(context: context)

        XCTAssertEqual(store.loadSnapshot(), snapshot)
        try store.saveSnapshot(snapshot)

        let record = try XCTUnwrap(context.fetch(FetchDescriptor<PersistentWorkoutState>()).first)
        XCTAssertTrue(record.payload.starts(with: Data("bplist".utf8)))
        let firstUpdatedAt = record.updatedAt
        try store.saveSnapshot(snapshot)
        XCTAssertEqual(record.updatedAt, firstUpdatedAt)
    }

    @MainActor
    func testPendingFriendActivitySharesRoundTripAndFilterBySnapshotOwner() {
        let persistence = InMemoryWorkoutPersistenceStore()
        let ownerID = UUID()
        let otherOwnerID = UUID()
        let workoutStart = PendingFriendActivityShare(ownerID: ownerID, kind: .workoutStarted, sourceID: UUID())
        let topLift = PendingFriendActivityShare(ownerID: ownerID, kind: .topLift, sourceID: UUID())
        let foreignShare = PendingFriendActivityShare(ownerID: otherOwnerID, kind: .workoutStarted, sourceID: UUID())

        let firstRepository = DemoRepository(workoutPersistenceStore: persistence)
        firstRepository.currentProfile.id = ownerID
        firstRepository.pendingFriendActivityShares = [workoutStart, topLift, foreignShare]

        XCTAssertTrue(firstRepository.persistWorkoutSnapshotReportingError())
        let restoredRepository = DemoRepository(workoutPersistenceStore: persistence)

        XCTAssertEqual(restoredRepository.currentProfile.id, ownerID)
        XCTAssertEqual(restoredRepository.pendingFriendActivityShares, [workoutStart, topLift])

        restoredRepository.clearLocalUserData()
        XCTAssertTrue(restoredRepository.pendingFriendActivityShares.isEmpty)
    }

    @MainActor
    func testLegacyWorkoutSnapshotWithoutPendingFriendSharesRestoresEmptyQueue() throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        _ = DemoRepository(workoutPersistenceStore: persistence)
        var snapshot = try XCTUnwrap(persistence.snapshot)
        var profile = try XCTUnwrap(snapshot.currentProfile)
        profile.id = UUID()
        snapshot.currentProfile = profile
        snapshot.pendingFriendActivityShares = [
            PendingFriendActivityShare(ownerID: profile.id, kind: .workoutStarted, sourceID: UUID())
        ]

        let encoded = try JSONEncoder().encode(snapshot)
        var legacyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyObject.removeValue(forKey: "pendingFriendActivityShares")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        let legacySnapshot = try JSONDecoder().decode(WorkoutPersistenceSnapshot.self, from: legacyData)
        let legacyRepository = DemoRepository(
            workoutPersistenceStore: InMemoryWorkoutPersistenceStore(snapshot: legacySnapshot)
        )

        XCTAssertNil(legacySnapshot.pendingFriendActivityShares)
        XCTAssertTrue(legacyRepository.pendingFriendActivityShares.isEmpty)
    }

    @MainActor
    func testFailedSynchronousSnapshotWriteRetainsPendingFriendActivityIntent() {
        let repository = DemoRepository(workoutPersistenceStore: FailingWorkoutPersistenceStore())
        let pending = PendingFriendActivityShare(
            ownerID: repository.currentProfile.id,
            kind: .topLift,
            sourceID: UUID()
        )
        repository.pendingFriendActivityShares = [pending]

        XCTAssertFalse(repository.persistWorkoutSnapshotReportingError())
        XCTAssertEqual(repository.pendingFriendActivityShares, [pending])
        XCTAssertTrue(repository.workoutSaveError?.contains("Simulated write failure") == true)
    }

    @MainActor
    func testDemoRepositoryReportsWorkoutSaveFailureAndRetainsInMemoryState() {
        let repository = DemoRepository(workoutPersistenceStore: FailingWorkoutPersistenceStore())
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Retained workout", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "Keep this in memory", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        repository.completedWorkouts = [workout]

        XCTAssertFalse(repository.persistWorkoutSnapshotReportingError())
        XCTAssertTrue(repository.workoutSaveError?.contains("Simulated write failure") == true)
        XCTAssertEqual(repository.completedWorkouts, [workout])
    }

    @MainActor
    func testDemoRepositoryUnchangedSnapshotFlushSkipsSaveAndRetriesFailure() {
        let persistence = CountingWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let initialSaveCount = persistence.saveCount

        repository.persistWorkoutSnapshotIfChanged()
        repository.persistWorkoutSnapshotIfChanged()
        XCTAssertEqual(persistence.saveCount, initialSaveCount)

        var preferences = repository.workoutPreferences
        preferences.defaultRestTimerEnabled = false
        repository.workoutPreferences = preferences
        repository.persistWorkoutSnapshotIfChanged()
        XCTAssertEqual(persistence.saveCount, initialSaveCount + 1)
        repository.persistWorkoutSnapshotIfChanged()
        XCTAssertEqual(persistence.saveCount, initialSaveCount + 1)

        persistence.failNextSave = true
        preferences.missedWorkoutRemindersEnabled = true
        repository.workoutPreferences = preferences
        repository.persistWorkoutSnapshotIfChanged()
        XCTAssertEqual(persistence.saveCount, initialSaveCount + 2)
        XCTAssertTrue(repository.workoutSaveError?.contains("Simulated write failure") == true)

        repository.persistWorkoutSnapshotIfChanged()
        XCTAssertEqual(persistence.saveCount, initialSaveCount + 3)
        XCTAssertNil(repository.workoutSaveError)
    }

    @MainActor
    func testWorkoutCompletionRestoresDraftWhenPersistenceFails() throws {
        let repository = DemoRepository(workoutPersistenceStore: FailingWorkoutPersistenceStore())
        let appState = AppState(repository: repository)
        let bench = try XCTUnwrap(appState.trainingExerciseLibrary.first { $0.id == "barbell_bench_press" })

        XCTAssertTrue(appState.startFreestyleWorkoutInstance())
        appState.addExercisesToActiveWorkout([bench])
        var setLog = try XCTUnwrap(repository.workoutSetLogs.first { $0.workoutID == repository.activeWorkout?.id })
        setLog.weight = 135
        setLog.reps = 5
        setLog.isComplete = true
        repository.updateWorkoutSetLog(setLog)
        let activeWorkoutID = try XCTUnwrap(repository.activeWorkout?.id)
        let draftSetLogs = repository.workoutSetLogs

        XCTAssertNil(appState.finishActiveWorkout(effort: 3, notes: ""))
        XCTAssertEqual(repository.activeWorkout?.id, activeWorkoutID)
        XCTAssertEqual(repository.workoutSetLogs, draftSetLogs)
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertTrue(appState.workoutCompletionError?.contains("Simulated write failure") == true)
    }

    @MainActor
    func testSubstitutingWeightedExerciseToTimedClearsDraftAndPreservesCompletedSet() throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let exerciseLibrary = ExerciseLibraryStore(repository: repository)
        let weighted = try XCTUnwrap(exerciseLibrary.createCustomExercise(
            name: "Weighted test press",
            bodyPart: "Chest",
            equipment: "Barbell",
            trackingType: "Weight + Reps"
        ))
        let timed = try XCTUnwrap(exerciseLibrary.createCustomExercise(
            name: "Timed test hold",
            bodyPart: "Chest",
            equipment: "Cable",
            trackingType: "Weight + Time"
        ))
        let workout = try XCTUnwrap(repository.startFreestyleWorkout(
            name: "Substitution test",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds
        ))
        repository.addExercisesToActiveWorkout([weighted])
        let original = try XCTUnwrap(repository.activeWorkout?.exercises.first)
        var logs = repository.workoutSetLogs
            .filter { $0.workoutID == workout.id && $0.prescriptionID == original.id }
            .sorted { $0.setNumber < $1.setNumber }
        let completedIndex = try XCTUnwrap(logs.indices.first)
        let partialIndex = try XCTUnwrap(logs.indices.dropFirst().first)

        logs[completedIndex].weight = 100
        logs[completedIndex].reps = 6
        logs[completedIndex].rpe = 8
        logs[completedIndex].isComplete = true
        repository.updateWorkoutSetLog(logs[completedIndex])
        logs[partialIndex].weight = 120
        logs[partialIndex].reps = 7
        logs[partialIndex].rpe = 9
        repository.updateWorkoutSetLog(logs[partialIndex])

        let replacement = try XCTUnwrap(repository.substituteActiveWorkoutExercise(
            currentExerciseID: original.id,
            substitute: timed
        ))
        let preservedCompletedSet = try XCTUnwrap(repository.workoutSetLogs.first { $0.id == logs[completedIndex].id })
        let replacementSets = repository.workoutSetLogs.filter {
            $0.workoutID == workout.id && $0.prescriptionID == replacement.id
        }
        let resetSet = try XCTUnwrap(replacementSets.first)

        XCTAssertEqual(replacement.trackingType, timed.trackingType)
        XCTAssertEqual(replacement.targetReps, timed.defaultReps)
        XCTAssertNil(replacement.targetLoadKilograms)
        XCTAssertEqual(preservedCompletedSet.prescriptionID, original.id)
        XCTAssertTrue(preservedCompletedSet.isComplete)
        XCTAssertEqual(preservedCompletedSet.weight, 100)
        XCTAssertEqual(preservedCompletedSet.reps, 6)
        XCTAssertEqual(preservedCompletedSet.rpe, 8)
        XCTAssertFalse(repository.workoutSetLogs.contains { $0.id == logs[partialIndex].id })
        XCTAssertEqual(replacementSets.count, original.targetSets - 1)
        XCTAssertFalse(resetSet.isComplete)
        XCTAssertNil(resetSet.weight)
        XCTAssertNil(resetSet.reps)
        XCTAssertNil(resetSet.rpe)
    }

    @MainActor
    func testLargeWorkoutSnapshotBackgroundPersistenceEnqueuePerformance() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self,
            configurations: configuration
        )
        let persistence = SwiftDataWorkoutPersistenceStore(context: container.mainContext)
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        var logs: [WorkoutSetLog] = []
        logs.reserveCapacity(25_000)
        for index in 0..<25_000 {
            let log = WorkoutSetLog(
                id: UUID(),
                prescriptionID: UUID(),
                performedAt: Date(timeIntervalSince1970: 1_800_000_000 - Double(index)),
                setNumber: index % 5 + 1,
                weight: Double(100 + index % 400),
                reps: index % 12 + 1,
                rpe: index % 10,
                isWarmup: index.isMultiple(of: 5),
                isComplete: true,
                workoutID: UUID(),
                recordedUnit: .pounds
            )
            logs.append(log)
        }
        repository.workoutSetLogs = logs
        let options = XCTMeasureOptions()
        options.iterationCount = 3

        measure(metrics: [XCTClockMetric()], options: options) {
            repository.persistWorkoutSnapshotWithoutBlockingUI()
        }
        // Keep the container alive until the asynchronous save completes, even
        // on slower simulators. Cancel/flush pending work before fixture teardown.
        defer { repository.persistWorkoutSnapshot() }
        for _ in 0..<200 {
            if persistence.loadSnapshot()?.setLogs.count == 25_000 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(persistence.loadSnapshot()?.setLogs.count, 25_000)
    }

    @MainActor
    func testDiskBackedRichWorkoutSnapshotSaveAndColdReloadPerformance() throws {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiftRankPersistenceBenchmark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directoryURL) }

        let schema = Schema([
            PersistentLiftRecord.self, PersistentSettings.self,
            PersistentWorkoutRecord.self, PersistentWorkoutState.self
        ])
        func makeContainer(at storeURL: URL) throws -> ModelContainer {
            let configuration = ModelConfiguration(
                "WorkoutPersistenceBenchmark",
                schema: schema,
                url: storeURL,
                cloudKitDatabase: .none
            )
            return try ModelContainer(for: schema, configurations: [configuration])
        }

        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        var completedWorkouts: [CompletedWorkout] = []
        var setLogs: [WorkoutSetLog] = []
        for workoutIndex in 0..<80 {
            let workoutID = UUID()
            let startedAt = referenceDate.addingTimeInterval(-Double(workoutIndex) * 86_400)
            let exercises = (0..<4).map { exerciseIndex in
                WorkoutExerciseSnapshot(
                    id: UUID(), sourcePrescriptionID: nil,
                    exerciseID: "benchmark_exercise_\(exerciseIndex)",
                    exerciseName: "Benchmark exercise \(exerciseIndex + 1)",
                    bodyPart: ["Chest", "Back", "Legs", "Shoulders"][exerciseIndex],
                    equipment: "Barbell", targetSets: 5, targetReps: "5-8",
                    restSeconds: 120, order: exerciseIndex, notes: "Recorded from a disk persistence benchmark.",
                    trackingType: "Weight + Reps"
                )
            }
            var workoutSets: [WorkoutSetLog] = []
            for (exerciseIndex, exercise) in exercises.enumerated() {
                for setIndex in 0..<5 {
                    let log = WorkoutSetLog(
                        id: UUID(), prescriptionID: exercise.id,
                        performedAt: startedAt.addingTimeInterval(Double(exerciseIndex * 300 + setIndex * 60)),
                        setNumber: setIndex + 1,
                        weight: Double(100 + workoutIndex + exerciseIndex * 10 + setIndex),
                        reps: 5 + setIndex, rpe: 6 + setIndex % 3,
                        isWarmup: false, isComplete: true, workoutID: workoutID,
                        recordedUnit: .pounds, completionSource: .manual
                    )
                    workoutSets.append(log)
                    setLogs.append(log)
                }
            }
            completedWorkouts.append(CompletedWorkout(
                id: workoutID, source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
                name: "Benchmark strength session \(workoutIndex + 1)",
                dayLabel: "Day \(workoutIndex % 7 + 1)",
                startedAt: startedAt, completedAt: startedAt.addingTimeInterval(1_800),
                duration: 1_800, effort: 3, notes: "Rich workout history sample for disk save and reload.",
                gymID: nil, bodyweight: 180, unit: .pounds,
                exercises: exercises, sets: workoutSets, linkedSubmissionIDs: []
            ))
        }

        let expectedSetCount = setLogs.count
        let expectedWorkoutCount = completedWorkouts.count
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        var iteration = 0
        measure(metrics: [XCTClockMetric()], options: options) {
            iteration += 1
            let storeURL = directoryURL.appendingPathComponent("workout-\(UUID().uuidString).store")
            let expectedWeight = 1_200 + Double(iteration)
            do {
                do {
                    let container = try makeContainer(at: storeURL)
                    let persistence = SwiftDataWorkoutPersistenceStore(context: ModelContext(container))
                    let repository = DemoRepository(workoutPersistenceStore: persistence)
                    repository.completedWorkouts = completedWorkouts
                    repository.workoutSetLogs = setLogs
                    var changedLog = repository.workoutSetLogs[0]
                    changedLog.weight = expectedWeight
                    repository.updateWorkoutSetLog(changedLog)
                    var changedWorkout = repository.completedWorkouts[0]
                    changedWorkout.sets[0].weight = expectedWeight
                    repository.completedWorkouts[0] = changedWorkout
                    XCTAssertTrue(repository.persistWorkoutSnapshotReportingError())
                    XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))
                }

                let container = try makeContainer(at: storeURL)
                let persistence = SwiftDataWorkoutPersistenceStore(context: ModelContext(container))
                let loaded = try XCTUnwrap(persistence.loadSnapshot())
                XCTAssertEqual(loaded.setLogs.count, expectedSetCount)
                XCTAssertEqual(loaded.completedWorkouts.count, expectedWorkoutCount)
                XCTAssertEqual(loaded.completedWorkouts[0].sets[0].weight, expectedWeight)
            } catch {
                XCTFail("Disk-backed workout save and cold reload failed: \(error)")
            }
        }
    }

    func testUsernameValidationRejectsAtSymbol() async {
        let service = MockProfileService(repository: DemoRepository())
        do {
            _ = try await service.changeUsername(currentUsername: "current", newUsername: "@Not Valid")
            XCTFail("Expected validation failure")
        } catch {
            XCTAssertEqual(error as? LiftRankServiceError, .invalidInput("Use 3–24 lowercase letters, numbers, or underscores."))
        }
    }

    func testWorkoutSyncPreservesAConflictCopy() async throws {
        let service = MockWorkoutSyncService()
        let plan = WorkoutPlan(id: UUID(), name: "Strength", createdAt: .now)
        let payload = WorkoutPlanSyncPayload(
            plan: plan,
            phases: [],
            weeks: [],
            sessions: [],
            prescriptions: [],
            progression: nil
        )
        let original = WorkoutPlanDocument(
            id: UUID(), ownerID: session.userID, revision: 0, name: "Strength",
            payload: try JSONEncoder().encode(payload), updatedAt: .now
        )
        guard case let .saved(saved) = try await service.savePlan(original, expectedRevision: 0) else {
            return XCTFail("Expected initial save")
        }
        var stale = original
        var stalePayload = payload
        stalePayload.plan.notes = "Stale edit"
        stale.payload = try JSONEncoder().encode(stalePayload)
        guard case let .conflict(server, localCopy) = try await service.savePlan(stale, expectedRevision: 0) else {
            return XCTFail("Expected a conflict")
        }
        XCTAssertEqual(server.revision, saved.revision)
        XCTAssertTrue(localCopy.isConflictCopy)
        XCTAssertNotEqual(localCopy.id, original.id)
    }

    func testWorkoutPlanConflictCopyIsCanonicalAndDeterministic() throws {
        let planID = UUID()
        let phaseA = WorkoutPhase(id: UUID(), planID: planID, name: "A", order: 0, goal: "Strength", durationWeeks: 4)
        let phaseB = WorkoutPhase(id: UUID(), planID: planID, name: "B", order: 1, goal: "Hypertrophy", durationWeeks: 3)
        let weekA = WorkoutWeek(id: UUID(), planID: planID, phaseID: phaseA.id, weekNumber: 1, title: "A1", notes: "")
        let weekB = WorkoutWeek(id: UUID(), planID: planID, phaseID: phaseB.id, weekNumber: 1, title: "B1", notes: "")
        let sessionA = WorkoutSession(id: UUID(), weekID: weekA.id, day: "Monday", name: "Bench", order: 0, notes: "")
        let sessionB = WorkoutSession(id: UUID(), weekID: weekA.id, day: "Friday", name: "Press", order: 1, notes: "")
        let prescription = WorkoutExercisePrescription(
            id: UUID(), sessionID: sessionA.id, exerciseID: "bench-press", exerciseName: "Bench Press",
            bodyPart: "Chest", equipment: "Barbell", sets: 3, reps: "5", restSeconds: 120, order: 0,
            notes: "Pause", targetLoadKilograms: 42.5
        )
        let plan = WorkoutPlan(
            id: planID, name: "Plan (Conflict copy) (Conflict copy)", createdAt: .now,
            isActive: false, queueEnabled: true, queuedSessionIDs: [sessionB.id, sessionA.id]
        )
        let payload = WorkoutPlanSyncPayload(
            plan: plan, phases: [phaseB, phaseA], weeks: [weekB, weekA],
            sessions: [sessionB, sessionA], prescriptions: [prescription],
            progression: WorkoutPlanProgressionSettings(
                planID: planID, sourceTemplateID: "strength", sourceTemplateVersion: 1,
                startedAt: .now, scheduledWeekdays: [1, 4], method: .linear,
                preferredUnit: .pounds, trainingMaxKilograms: ["bench-press": 100]
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let sortedEncoder = JSONEncoder()
        sortedEncoder.outputFormatting = [.sortedKeys]
        let ordinaryJSON = try encoder.encode(payload)
        var reorderedPayload = payload
        reorderedPayload.phases.reverse()
        let sortedJSON = try sortedEncoder.encode(reorderedPayload)
        XCTAssertNotEqual(ordinaryJSON, sortedJSON)

        let decoded = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: ordinaryJSON)
        let reordered = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: sortedJSON)
        XCTAssertEqual(decoded.canonicalized, reordered.canonicalized)
        XCTAssertEqual(decoded.conflictBaseName, "Plan")
        XCTAssertEqual(decoded.conflictCopyName, "Plan (Conflict copy)")

        let ownerID = UUID()
        let document = WorkoutPlanDocument(
            id: planID, ownerID: ownerID, revision: 7, name: plan.name,
            payload: ordinaryJSON, updatedAt: .now
        )
        let equivalentDocument = WorkoutPlanDocument(
            id: planID, ownerID: ownerID, revision: 7, name: plan.name,
            payload: sortedJSON, updatedAt: .now
        )
        let first = try document.conflictCopy(expectedRevision: 6)
        let retry = try equivalentDocument.conflictCopy(expectedRevision: 6)
        let firstPayload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: first.payload)
        let retryPayload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: retry.payload)

        XCTAssertEqual(first.id, retry.id)
        XCTAssertEqual(firstPayload, retryPayload)
        XCTAssertEqual(first.name, "Plan (Conflict copy)")
        XCTAssertEqual(first.conflictOfRevision, 6)
        XCTAssertTrue(first.isConflictCopy)
        let copyComparison = try XCTUnwrap(firstPayload.duplicateComparisonPayload)
        XCTAssertEqual(copyComparison, try XCTUnwrap(decoded.duplicateComparisonPayload))
        XCTAssertEqual(firstPayload.plan.queuedSessionIDs.count, 2)
        XCTAssertEqual(firstPayload.progression?.planID, first.id)

        var differentCreationDate = firstPayload
        differentCreationDate.plan.createdAt = differentCreationDate.plan.createdAt.addingTimeInterval(1)
        XCTAssertNotEqual(differentCreationDate.duplicateComparisonPayload, decoded.duplicateComparisonPayload)

        var differentTarget = firstPayload
        differentTarget.prescriptions[0].targetLoadKilograms = 43
        XCTAssertNotEqual(differentTarget.duplicateComparisonPayload, decoded.duplicateComparisonPayload)
        var differentQueue = firstPayload
        differentQueue.plan.queuedSessionIDs.reverse()
        XCTAssertNotEqual(differentQueue.duplicateComparisonPayload, decoded.duplicateComparisonPayload)
        var differentProgression = firstPayload
        differentProgression.progression?.trainingMaxKilograms["bench-press"] = 101
        XCTAssertNotEqual(differentProgression.duplicateComparisonPayload, decoded.duplicateComparisonPayload)
    }

    @MainActor
    func testWorkoutSyncRemovesAStaleOfflinePlanWhenTheServerHasATombstone() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let plan = WorkoutPlan(id: UUID(), name: "Deleted on website", createdAt: .now)
        let ownerID = repository.currentProfile.id
        repository.workoutPlans = [plan]
        let store = WorkoutSyncStore(repository: repository, service: service)
        await store.synchronizeWorkoutPlans()
        let deletionConfirmed = try await service.deletePlan(id: plan.id, ownerID: ownerID)
        XCTAssertTrue(deletionConfirmed)

        await store.synchronizeWorkoutPlans()

        let remainingPlans = try await service.plans(ownerID: ownerID)
        let deletedIDs = try await service.workoutPlanDeletionIDs(ownerID: ownerID)
        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
        XCTAssertFalse(repository.workoutPlans.contains { $0.name == "\(plan.name) (Conflict copy)" })
        XCTAssertFalse(repository.pendingRemoteWorkoutPlanDeletions.contains(plan.id))
        XCTAssertFalse(remainingPlans.contains { $0.id == plan.id })
        XCTAssertTrue(deletedIDs.contains(plan.id))
    }

    @MainActor
    func testWorkoutSyncStoreOwnsCompletedUploadQueueAndIdempotentRetry() async throws {
        let disk = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: disk)
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let completedAt = Date.now
        let retired = try XCTUnwrap(MockData.originalTrainingExercises.first { !MockData.canSelectExercise($0.id) })
        let historical = WorkoutExerciseSnapshot(
            id: UUID(), sourcePrescriptionID: nil, exerciseID: retired.id, exerciseName: retired.name,
            bodyPart: retired.bodyPart, equipment: retired.equipment, targetSets: 3, targetReps: "8",
            restSeconds: 90, order: 0, notes: "Preserve this setup", rankingExerciseID: nil
        )
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Synced workout", dayLabel: "Today", startedAt: completedAt.addingTimeInterval(-600),
            completedAt: completedAt, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [historical], sets: [], linkedSubmissionIDs: []
        )
        let snapshot = CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout),
            completedAt: completedAt
        )

        store.enqueueCompletedWorkout(snapshot)
        store.enqueueCompletedWorkout(snapshot)
        XCTAssertEqual(store.pendingCompletedWorkoutUploads.map(\.id), [snapshot.id])
        XCTAssertEqual(store.historySyncState, .local)

        repository.persistWorkoutSnapshot()
        let reloaded = DemoRepository(workoutPersistenceStore: disk)
        let retry = WorkoutSyncStore(repository: reloaded, service: service)
        XCTAssertEqual(retry.pendingCompletedWorkoutUploads, [snapshot])
        await retry.synchronizeCompletedWorkoutHistory()
        await retry.synchronizeCompletedWorkoutHistory()

        XCTAssertTrue(retry.pendingCompletedWorkoutUploads.isEmpty)
        XCTAssertEqual(retry.historySyncState, .synced)
        let uploaded = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertEqual(uploaded.map(\.id), [snapshot.id])
        XCTAssertEqual(uploaded.map(\.payload), [snapshot.payload])
        XCTAssertEqual(reloaded.completedWorkouts.first { $0.id == workout.id }?.exercises, [historical])
    }

    @MainActor
    func testWorkoutSyncStoreSurfacesUnreadableRemoteWorkoutsAndRecoversOnRetry() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let localCompletedAt = Date.now.addingTimeInterval(-3_600)
        let localWorkout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Local workout", dayLabel: "Monday", startedAt: localCompletedAt.addingTimeInterval(-600),
            completedAt: localCompletedAt, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        repository.completedWorkouts = [localWorkout]

        var validWorkout = localWorkout
        validWorkout.id = UUID()
        validWorkout.name = "Remote valid workout"
        validWorkout.startedAt = .now.addingTimeInterval(-1_200)
        validWorkout.completedAt = .now
        let unreadableID = UUID()
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: validWorkout.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(validWorkout),
            completedAt: validWorkout.completedAt
        ))
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: unreadableID,
            ownerID: repository.currentProfile.id,
            payload: Data("not a workout payload".utf8),
            completedAt: .now
        ))

        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == localWorkout.id })
        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == validWorkout.id })
        XCTAssertEqual(store.unreadableRemoteWorkoutCount, 1)
        XCTAssertEqual(store.historySyncState, .needsAttention)

        var correctedWorkout = validWorkout
        correctedWorkout.id = unreadableID
        correctedWorkout.name = "Corrected remote workout"
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: unreadableID,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(correctedWorkout),
            completedAt: correctedWorkout.completedAt
        ))
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(store.unreadableRemoteWorkoutCount, 0)
        XCTAssertEqual(store.historySyncState, .synced)
        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == localWorkout.id })
        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == validWorkout.id })
        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == correctedWorkout.id })
    }

    @MainActor
    func testWorkoutSyncStoreSurfacesNeedsAttentionAfterUploadFailure() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = FailingCompletedWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let completedAt = Date.now
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Retry workout", dayLabel: "Today", startedAt: completedAt.addingTimeInterval(-600),
            completedAt: completedAt, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        let snapshot = CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout),
            completedAt: completedAt
        )

        store.enqueueCompletedWorkout(snapshot)
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(store.historySyncState, .needsAttention)
        XCTAssertEqual(store.pendingCompletedWorkoutUploads.map(\.id), [snapshot.id])

        service.shouldFailUploads = false
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(store.historySyncState, .synced)
        XCTAssertTrue(store.pendingCompletedWorkoutUploads.isEmpty)
        let uploadedWorkoutIDs = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id).map(\.id)
        XCTAssertEqual(uploadedWorkoutIDs, [snapshot.id])
    }

    @MainActor
    func testWorkoutSyncStoreUpdatesAnExistingCompletedWorkoutSnapshot() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workoutID = UUID()
        let original = CompletedWorkoutSnapshot(
            id: workoutID,
            ownerID: repository.currentProfile.id,
            payload: Data("original".utf8),
            completedAt: .now
        )
        try await service.uploadCompletedWorkout(original)

        let edited = CompletedWorkoutSnapshot(
            id: workoutID,
            ownerID: repository.currentProfile.id,
            payload: Data("edited".utf8),
            completedAt: original.completedAt
        )
        store.enqueueCompletedWorkout(edited)
        await store.synchronizeCompletedWorkoutHistory()

        let remote = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertEqual(remote.count, 1)
        XCTAssertEqual(try XCTUnwrap(remote.first).payload, Data("edited".utf8))
    }

    @MainActor
    func testWorkoutSyncStoreReplacesAnAlreadyQueuedCompletedWorkoutSnapshot() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workoutID = UUID()
        let original = CompletedWorkoutSnapshot(
            id: workoutID,
            ownerID: repository.currentProfile.id,
            payload: Data("original".utf8),
            completedAt: .now
        )
        let edited = CompletedWorkoutSnapshot(
            id: workoutID,
            ownerID: repository.currentProfile.id,
            payload: Data("edited".utf8),
            completedAt: original.completedAt
        )

        store.enqueueCompletedWorkout(original)
        store.enqueueCompletedWorkout(edited)

        XCTAssertEqual(store.pendingCompletedWorkoutUploads.map(\.payload), [edited.payload])
        await store.synchronizeCompletedWorkoutHistory()

        let remote = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertEqual(remote.map(\.payload), [edited.payload])
    }

    @MainActor
    func testPRSharingWaitsForInFlightHistoryAndUploadsNewWorkoutOnce() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedCompletedWorkoutUploadService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let ownerID = repository.currentProfile.id
        let first = CompletedWorkoutSnapshot(id: UUID(), ownerID: ownerID, payload: Data(), completedAt: .now)
        let new = CompletedWorkoutSnapshot(id: UUID(), ownerID: ownerID, payload: Data(), completedAt: .now)
        store.enqueueCompletedWorkout(first)
        let sync = Task { await store.synchronizeCompletedWorkoutHistory() }
        while !service.requestStarted { await Task.yield() }
        store.enqueueCompletedWorkout(new)
        let ready = Task { await store.prepareForPRSharing(workoutID: new.id, ownerID: ownerID) }
        await Task.yield()
        service.pauseUploads = false
        service.release()
        await sync.value
        let canShare = await ready.value
        XCTAssertTrue(canShare)
        XCTAssertTrue(store.pendingCompletedWorkoutUploads.isEmpty)
        let uploaded = try await service.completedWorkouts(since: nil, ownerID: ownerID)
        XCTAssertEqual(uploaded.map(\.id), [first.id, new.id])
        let otherOwner = await store.prepareForPRSharing(workoutID: new.id, ownerID: UUID())
        XCTAssertFalse(otherOwner)
    }

    @MainActor
    func testWorkoutSyncStorePreservesANewerEditQueuedDuringUpload() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedCompletedWorkoutUploadService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workoutID = UUID()
        let original = CompletedWorkoutSnapshot(
            id: workoutID,
            ownerID: repository.currentProfile.id,
            payload: Data("original".utf8),
            completedAt: .now
        )
        var edited = original
        edited.payload = Data("edited".utf8)
        store.enqueueCompletedWorkout(original)

        let sync = Task { await store.synchronizeCompletedWorkoutHistory() }
        while !service.requestStarted {
            await Task.yield()
        }
        XCTAssertEqual(store.historySyncState, .syncing)
        store.enqueueCompletedWorkout(edited)
        service.release()
        await sync.value

        XCTAssertEqual(repository.pendingCompletedWorkoutUploads, [edited])
    }

    @MainActor
    func testWorkoutSyncStoreAppliesRemoteEditWhenNoLocalUploadIsPending() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Original", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "Local", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        repository.completedWorkouts = [workout]
        var edited = workout
        edited.name = "Remote edit"
        edited.notes = "Updated elsewhere"
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: edited.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(edited),
            completedAt: edited.completedAt
        ))

        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(repository.completedWorkouts, [edited])
    }

    func testWebsiteWorkoutSnapshotImportsOnceWithCanonicalLoadsAndPrivacy() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        // Output from the released website's completedWorkoutPayload for a warmup and a private working set.
        let payload = Data("""
        {
          "id": "00000000-0000-4000-8000-000000000001",
          "source": "freestyle",
          "name": "Website Bench",
          "dayLabel": "Logged workout",
          "startedAt": 819313200,
          "completedAt": 819315000,
          "duration": 1800,
          "effort": 4,
          "notes": "Private workout note",
          "unit": "kilograms",
          "exercises": [
            {
              "id": "00000000-0000-4000-8000-000000000002", "exerciseID": "barbell_bench_press", "exerciseName": "Barbell Bench Press",
              "bodyPart": "Chest", "equipment": "Barbell", "targetSets": 1,
              "targetReps": "8", "restSeconds": 120, "order": 0,
              "notes": "", "trackingType": "Weight + Reps", "muscleProfile": {"orientation": "split", "primary": ["chest"], "secondary": ["frontDelts", "triceps"]}
            }
          ],
          "sets": [
            {
              "id": "00000000-0000-4000-8000-000000000003", "prescriptionID": "00000000-0000-4000-8000-000000000002", "performedAt": 819315000,
              "setNumber": 1, "weight": 50, "reps": 10,
              "rpe": null, "isWarmup": true, "isPrivate": false,
              "isComplete": true, "workoutID": "00000000-0000-4000-8000-000000000001", "recordedUnit": "kilograms",
              "completionSource": "manual", "hasTriggeredRestTimer": false, "suppressAutoCompletion": false
            },
            {
              "id": "00000000-0000-4000-8000-000000000004", "prescriptionID": "00000000-0000-4000-8000-000000000002", "performedAt": 819315000,
              "setNumber": 2, "weight": 72.5, "reps": 8,
              "rpe": 7, "isWarmup": false, "isPrivate": true,
              "isComplete": true, "workoutID": "00000000-0000-4000-8000-000000000001", "recordedUnit": "kilograms",
              "completionSource": "manual", "hasTriggeredRestTimer": false, "suppressAutoCompletion": false
            }
          ],
          "linkedSubmissionIDs": []
        }
        """.utf8)
        let workoutID = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        let completedAt = Date(timeIntervalSinceReferenceDate: 819315000)
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: workoutID, ownerID: repository.currentProfile.id, payload: payload, completedAt: completedAt
        ))

        await store.synchronizeCompletedWorkoutHistory()
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertEqual(repository.completedWorkouts.map(\.id), [workoutID])
        let workout = try XCTUnwrap(repository.completedWorkouts.first)
        XCTAssertEqual(workout.completedAt, completedAt)
        XCTAssertEqual(workout.duration, 1800)
        XCTAssertEqual(workout.exercises.first?.exerciseID, "barbell_bench_press")
        XCTAssertNil(workout.isPublic)
        XCTAssertEqual(workout.completedWorkingSets.count, 1)
        let workingSet = try XCTUnwrap(workout.completedWorkingSets.first)
        XCTAssertEqual(workingSet.workoutID, workoutID)
        XCTAssertEqual(workingSet.weight, 72.5)
        XCTAssertEqual(workingSet.recordedUnit, .kilograms)
        XCTAssertEqual(workingSet.reps, 8)
        XCTAssertEqual(workingSet.isPrivate, true)
    }

    @MainActor
    func testWorkoutVisibilityDefaultsAndLegacyHistoryStayDistinct() throws {
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Workout", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "Private note", gymID: nil,
            bodyweight: 190, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        XCTAssertEqual(workout.isPublic, false)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(workout)) as? [String: Any])
        legacy.removeValue(forKey: "isPublic")
        let restored = try JSONDecoder().decode(CompletedWorkout.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.isPublic)
        let summary = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PublicWorkoutSummary(workout: workout))) as? [String: Any])
        XCTAssertNil(summary["notes"])
        XCTAssertNil(summary["bodyweight"])
        XCTAssertNil(summary["gymID"])
    }

    @MainActor
    func testWorkoutVisibilitySaveUploadsAndPreservesPrivateDecision() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Workout", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "Private", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: [], isPublic: false
        )
        try await store.saveCompletedWorkoutVisibility(CompletedWorkoutSnapshot(
            id: workout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
        ))
        XCTAssertEqual(repository.completedWorkouts.first?.isPublic, false)
        XCTAssertTrue(store.pendingCompletedWorkoutUploads.isEmpty)
    }

    @MainActor
    func testWorkoutVisibilityWaitsForOlderUploadBeforeSavingPrivateDecision() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedCompletedWorkoutUploadService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        var workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Workout", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "Private", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: [], isPublic: true
        )
        let original = CompletedWorkoutSnapshot(
            id: workout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
        )
        store.enqueueCompletedWorkout(original)
        let firstSync = Task { await store.synchronizeCompletedWorkoutHistory() }
        while !service.requestStarted { await Task.yield() }
        var privateSnapshot = original
        workout.isPublic = false
        privateSnapshot.payload = try JSONEncoder().encode(workout)
        let decision = privateSnapshot
        let privacySave = Task { try await store.saveCompletedWorkoutVisibility(decision) }
        service.requestStarted = false
        service.release()
        await firstSync.value
        while !service.requestStarted { await Task.yield() }
        service.release()
        try await privacySave.value
        let remote = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertEqual(remote.first?.payload, decision.payload)
        XCTAssertEqual(repository.completedWorkouts.first?.isPublic, false)
        XCTAssertTrue(store.pendingCompletedWorkoutUploads.isEmpty)
    }

    @MainActor
    func testWorkoutSyncRequiresConfirmedTombstoneBeforeRemovingSavedHistory() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        func workout(_ name: String) -> CompletedWorkout {
            CompletedWorkout(
                id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
                name: name, dayLabel: "Monday", startedAt: .now.addingTimeInterval(-600),
                completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
                bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
            )
        }
        let remotelySynced = workout("Synced workout")
        let localOnly = workout("Local-only workout")
        repository.completedWorkouts = [remotelySynced, localOnly]
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: remotelySynced.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(remotelySynced),
            completedAt: remotelySynced.completedAt
        ))

        await store.synchronizeCompletedWorkoutHistory()
        XCTAssertEqual(repository.syncedCompletedWorkoutIDs, [remotelySynced.id])

        // A history response can omit rows without a deletion.
        let emptyReadService = MockWorkoutSyncService()
        await WorkoutSyncStore(repository: repository, service: emptyReadService).synchronizeCompletedWorkoutHistory()
        XCTAssertEqual(Set(repository.completedWorkouts.map(\.id)), [remotelySynced.id, localOnly.id])
        XCTAssertEqual(repository.syncedCompletedWorkoutIDs, [remotelySynced.id])

        try await service.deleteCompletedWorkout(id: remotelySynced.id, ownerID: repository.currentProfile.id)
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertFalse(repository.completedWorkouts.contains { $0.id == remotelySynced.id })
        XCTAssertTrue(repository.completedWorkouts.contains { $0.id == localOnly.id })
        XCTAssertTrue(repository.syncedCompletedWorkoutIDs.isEmpty)
    }

    @MainActor
    func testSyncedWorkoutIDsPersistAcrossRepositoryRestoration() {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let syncedIDs: Set<UUID> = [UUID(), UUID()]
        repository.syncedCompletedWorkoutIDs = syncedIDs
        repository.persistWorkoutSnapshot()

        let restoredRepository = DemoRepository(workoutPersistenceStore: persistence)

        XCTAssertEqual(restoredRepository.syncedCompletedWorkoutIDs, syncedIDs)
    }

    @MainActor
    func testSyncedBodyweightIDsPersistAcrossRepositoryRestoration() {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let syncedIDs: Set<UUID> = [UUID(), UUID()]
        repository.syncedBodyweightEntryIDs = syncedIDs
        repository.persistWorkoutSnapshot()

        let restoredRepository = DemoRepository(workoutPersistenceStore: persistence)

        XCTAssertEqual(restoredRepository.syncedBodyweightEntryIDs, syncedIDs)
    }

    @MainActor
    func testWorkoutSyncStoreClearsHistoryAndQueuesForANewAccount() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workout = CompletedWorkout(
            id: UUID(),
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "Freestyle Workout",
            dayLabel: "Friday",
            startedAt: .now.addingTimeInterval(-600),
            completedAt: .now,
            duration: 600,
            effort: 3,
            notes: "Private history",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [],
            sets: [],
            linkedSubmissionIDs: []
        )
        repository.completedWorkouts = [workout]
        repository.pendingCompletedWorkoutUploads = [CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: repository.currentProfile.id,
            payload: Data("old-account".utf8),
            completedAt: workout.completedAt
        )]
        repository.deletedCompletedWorkoutIDs = [workout.id]
        repository.workoutFeedback = [WorkoutFeedback(
            id: UUID(), sessionID: UUID(), completedAt: .now, effort: 4, notes: "Old account"
        )]
        repository.workoutEntries = [WorkoutExerciseEntry(
            id: UUID(), planID: UUID(), week: 1, date: .now, day: "Monday", workout: "Private",
            exercise: "Bench Press", muscleGroup: "Chest", targetSets: 3, targetReps: "5",
            sets: [], isDone: true, notes: "Old account"
        )]
        repository.workoutSetLogs = [WorkoutSetLog(
            id: UUID(), prescriptionID: UUID(), performedAt: .now, setNumber: 1,
            weight: 225, reps: 5, rpe: nil, isWarmup: false, isComplete: true,
            workoutID: nil, recordedUnit: .pounds
        )]
        let customPlan = WorkoutPlan(id: UUID(), name: "Private plan", createdAt: .now)
        repository.addWorkoutPlan(customPlan)
        repository.pendingRemoteWorkoutPlanDeletions = [customPlan.id]

        repository.currentProfile.id = UUID()
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertTrue(repository.pendingCompletedWorkoutUploads.isEmpty)
        XCTAssertTrue(repository.deletedCompletedWorkoutIDs.isEmpty)
        XCTAssertTrue(repository.workoutFeedback.isEmpty)
        XCTAssertTrue(repository.workoutEntries.isEmpty)
        XCTAssertTrue(repository.workoutSetLogs.isEmpty)
        XCTAssertFalse(repository.workoutPlans.contains { $0.id == customPlan.id })
        XCTAssertTrue(repository.pendingRemoteWorkoutPlanDeletions.isEmpty)
        let remote = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertTrue(remote.isEmpty)
    }

    @MainActor
    func testWorkoutSyncStoreDoesNotDeletePreviousUsersSnapshotAfterAccountSwitch() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let snapshot = CompletedWorkoutSnapshot(
            id: UUID(), ownerID: repository.currentProfile.id, payload: Data("old-account".utf8), completedAt: .now
        )
        try await service.uploadCompletedWorkout(snapshot)
        repository.deletedCompletedWorkoutIDs = [snapshot.id]

        repository.currentProfile.id = UUID()
        let nextAccountDeletion = UUID()
        repository.deletedCompletedWorkoutIDs = [nextAccountDeletion]
        await store.synchronizeDeletedCompletedWorkout(id: snapshot.id, ownerID: snapshot.ownerID)

        let remainingSnapshots = try await service.completedWorkouts(since: nil, ownerID: snapshot.ownerID)
        XCTAssertEqual(remainingSnapshots.map(\.id), [snapshot.id])
        XCTAssertEqual(repository.deletedCompletedWorkoutIDs, [nextAccountDeletion])
    }

    func testSupabaseWorkoutUploadRejectsSnapshotForDifferentAuthenticatedUser() async throws {
        let authenticatedUserID = UUID()
        let client = try makeLocalSupabaseClient(authenticatedUserID: authenticatedUserID)
        let service = SupabaseWorkoutSyncService(client: client, fetch: workoutSyncTestFetch())
        let requestState = WorkoutSyncMockURLProtocol.state
        requestState.reset()

        let mismatched = CompletedWorkoutSnapshot(
            id: UUID(), ownerID: UUID(), payload: Data("private workout".utf8), completedAt: .now
        )
        do {
            try await service.uploadCompletedWorkout(mismatched)
            XCTFail("An upload owned by another account should be rejected.")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }
        XCTAssertTrue(requestState.requests.isEmpty, "Mismatched ownership must fail before any REST request.")

        let matching = CompletedWorkoutSnapshot(
            id: UUID(), ownerID: authenticatedUserID, payload: Data("private workout".utf8), completedAt: .now
        )
        try await service.uploadCompletedWorkout(matching)
        XCTAssertEqual(requestState.requests.count, 1)
        XCTAssertEqual(requestState.requests.first?.url?.path, "/rest/v1/completed_workout_snapshots")
    }

    func testSupabaseCompletedWorkoutHistoryFetchesStablePages() async throws {
        let ownerID = UUID()
        let client = try makeLocalSupabaseClient(authenticatedUserID: ownerID)
        let requestState = WorkoutSyncMockURLProtocol.state
        requestState.reset()
        func response(count: Int, start: Int) throws -> Data {
            let rows = (start..<(start + count)).map { index in
                [
                    "id": UUID().uuidString,
                    "owner_id": ownerID.uuidString,
                    "payload": Data("workout-\(index)".utf8).base64EncodedString(),
                    "completed_at": "2026-01-01T00:00:00Z"
                ]
            }
            return try JSONSerialization.data(withJSONObject: rows)
        }
        requestState.enqueueResponses([try response(count: 200, start: 0), try response(count: 1, start: 200)])

        let snapshots = try await SupabaseWorkoutSyncService(client: client, fetch: workoutSyncTestFetch())
            .completedWorkouts(since: nil, ownerID: ownerID)

        XCTAssertEqual(snapshots.count, 201)
        XCTAssertEqual(requestState.requests.count, 2)
        XCTAssertEqual(queryValue("offset", from: requestState.requests[0]), "0")
        XCTAssertEqual(queryValue("limit", from: requestState.requests[0]), "200")
        XCTAssertEqual(queryValue("offset", from: requestState.requests[1]), "200")
        XCTAssertEqual(queryValue("limit", from: requestState.requests[1]), "200")
        XCTAssertTrue(requestState.requests[0].url?.query?.contains("completed_at.asc") == true)
        XCTAssertTrue(requestState.requests[0].url?.query?.contains("id.asc") == true)
    }

    func testPublicWorkoutSummaryServiceMapsRestrictedRPCResponse() async throws {
        let userID = UUID()
        let workoutID = UUID()
        let client = try makeLocalSupabaseClient(authenticatedUserID: userID)
        let state = WorkoutSyncMockURLProtocol.state
        state.reset()
        state.enqueueResponses([try JSONSerialization.data(withJSONObject: [[
            "id": workoutID.uuidString, "name": "Full Body B", "completed_at": "2026-10-24T12:00:00Z",
            "duration": 600, "set_count": 16, "exercise_names": ["Bench press", "Row"]
        ]])])
        let summaries = try await SupabaseWorkoutSyncService(client: client).publicWorkoutSummaries(for: userID)
        let summary = try XCTUnwrap(summaries.first)
        XCTAssertEqual(summary.id, workoutID)
        XCTAssertEqual(summary.name, "Full Body B")
        XCTAssertEqual(summary.setCount, 16)
        XCTAssertEqual(summary.exerciseNames, ["Bench press", "Row"])
        XCTAssertEqual(state.requests.first?.url?.path, "/rest/v1/rpc/get_profile_workout_summaries")
    }

    func testSupabaseBlockListFetchesBeyondOnePage() async throws {
        let client = try makeLocalSupabaseClient(authenticatedUserID: UUID())
        let requestState = WorkoutSyncMockURLProtocol.state
        requestState.reset()
        requestState.enqueueResponses([
            try makeBlockListResponse(count: 500, startingAt: 0),
            try makeBlockListResponse(count: 1, startingAt: 500)
        ])

        let blocks = try await SupabaseSocialService(client: client).blocks()

        XCTAssertEqual(blocks.count, 501)
        XCTAssertEqual(requestState.requests.count, 2)
        XCTAssertEqual(queryValue("offset", from: requestState.requests[0]), "0")
        XCTAssertEqual(queryValue("limit", from: requestState.requests[0]), "500")
        XCTAssertEqual(queryValue("offset", from: requestState.requests[1]), "500")
        XCTAssertEqual(queryValue("limit", from: requestState.requests[1]), "500")
    }

    func testSupabaseForumThreadFetchesCommentsAcrossStablePages() async throws {
        let client = try makeLocalSupabaseClient(authenticatedUserID: UUID())
        let requestState = WorkoutSyncMockURLProtocol.state
        requestState.reset()
        let postID = UUID()
        let authorID = UUID()
        requestState.enqueueResponses([
            try makeForumPostResponse(postID: postID, authorID: authorID),
            try makeForumCommentsResponse(count: 500, postID: postID, authorID: authorID, start: 0),
            try makeForumCommentsResponse(count: 2, postID: postID, authorID: authorID, start: 499),
            Data("[]".utf8)
        ])

        let fetchedThread = try await SupabaseForumService(client: client).thread(postID: postID)
        let thread = try XCTUnwrap(fetchedThread)

        XCTAssertEqual(thread.comments.count, 501)
        XCTAssertEqual(Set(thread.comments.map(\.id)).count, 501)
        let commentRequests = requestState.requests.filter { $0.url?.path == "/rest/v1/forum_comments" }
        XCTAssertEqual(commentRequests.count, 2)
        XCTAssertEqual(queryValue("offset", from: commentRequests[0]), "0")
        XCTAssertEqual(queryValue("limit", from: commentRequests[0]), "500")
        XCTAssertEqual(queryValue("offset", from: commentRequests[1]), "500")
        XCTAssertEqual(queryValue("limit", from: commentRequests[1]), "500")
        XCTAssertTrue(commentRequests[0].url?.query?.contains("created_at.asc") == true)
        XCTAssertTrue(commentRequests[0].url?.query?.contains("id.asc") == true)
    }

    func testSupabaseLeaderboardFetchesRankedRowsBeyondFirstPage() async throws {
        let client = try makeLocalSupabaseClient(authenticatedUserID: UUID())
        let requestState = WorkoutSyncMockURLProtocol.state
        requestState.reset()
        requestState.enqueueResponses([
            try makeRankedLiftResponse(count: 200, startingAt: 0), Data("[]".utf8),
            try makeRankedLiftResponse(count: 1, startingAt: 200), Data("[]".utf8)
        ])

        let entries = try await SupabaseLeaderboardService(client: client).entries(
            filters: LeaderboardFilters(exerciseID: "barbell-bench-press", rankingType: .absolute),
            verifiedOnly: false
        )

        let rankingRequests = requestState.requests.filter { $0.url?.path == "/rest/v1/rpc/get_ranked_lift_ids" }
        XCTAssertTrue(entries.isEmpty, "The fixture omits hydrated profiles and lifts.")
        guard rankingRequests.count == 2 else { return XCTFail("Expected two ranking pages, got \(rankingRequests.count)") }
        XCTAssertEqual(queryValue("offset", from: rankingRequests[0]), "0")
        XCTAssertEqual(queryValue("limit", from: rankingRequests[0]), "200")
        XCTAssertEqual(queryValue("offset", from: rankingRequests[1]), "200")
        XCTAssertEqual(queryValue("limit", from: rankingRequests[1]), "200")
    }

    private func queryValue(_ name: String, from request: URLRequest) -> String? {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return components.queryItems?.first(where: { $0.name == name })?.value
    }

    private func makeRankedLiftResponse(count: Int, startingAt: Int) throws -> Data {
        let rows = (startingAt..<(startingAt + count)).map { index in
            [
                "rank": index + 1,
                "lift_id": UUID().uuidString,
                "user_id": UUID().uuidString,
                "rank_movement": 0,
                "score": Double(startingAt + count - index),
                "bodyweight_visible": true
            ] as [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: rows)
    }

    private func makeBlockListResponse(count: Int, startingAt: Int) throws -> Data {
        let dateFormatter = ISO8601DateFormatter()
        let rows = (startingAt..<(startingAt + count)).map { index in
            [
                "blocker_id": UUID().uuidString,
                "blocked_id": UUID().uuidString,
                "created_at": dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(index)))
            ]
        }
        return try JSONSerialization.data(withJSONObject: rows)
    }

    private func makeForumPostResponse(postID: UUID, authorID: UUID) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "id": postID.uuidString,
            "community_id": NSNull(),
            "gym_id": UUID().uuidString,
            "author_id": authorID.uuidString,
            "kind": "Discussion",
            "title": "Large thread",
            "attachments": [],
            "body": "Thread body",
            "tag": NSNull(),
            "lift_id": NSNull(),
            "is_pinned": false,
            "is_locked": false,
            "created_at": "2026-01-01T00:00:00Z",
            "forum_post_votes": [],
            "forum_comments": [["count": 501]]
        ])
    }

    private func makeForumCommentsResponse(count: Int, postID: UUID, authorID: UUID, start: Int) throws -> Data {
        let rows = (start..<(start + count)).map { index in
            [
                "id": String(format: "00000000-0000-4000-8000-%012d", index),
                "post_id": postID.uuidString,
                "author_id": authorID.uuidString,
                "parent_comment_id": NSNull(),
                "body": "Comment \(index)",
                "created_at": "2026-01-01T00:00:00Z",
                "forum_comment_votes": []
            ] as [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: rows)
    }

    private func workoutSyncTestFetch() -> PostgrestClient.FetchHandler {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkoutSyncMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return { try await session.data(for: $0) }
    }

    private func makeLocalSupabaseClient(authenticatedUserID: UUID) throws -> SupabaseClient {
        let now = Date.now
        let user = User(
            id: authenticatedUserID,
            appMetadata: [:],
            userMetadata: [:],
            aud: "authenticated",
            createdAt: now,
            updatedAt: now
        )
        let session = Session(
            accessToken: "local-test-token",
            tokenType: "bearer",
            expiresIn: 3600,
            expiresAt: now.addingTimeInterval(3600).timeIntervalSince1970,
            refreshToken: "local-test-refresh-token",
            user: user
        )
        let storage = WorkoutSyncMockAuthStorage()
        try storage.store(key: "workout-sync-test-session", value: JSONEncoder().encode(session))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkoutSyncMockURLProtocol.self]
        let options = SupabaseClientOptions(
            auth: .init(
                storage: storage,
                storageKey: "workout-sync-test-session",
                autoRefreshToken: false,
                emitLocalSessionAsInitialSession: true
            ),
            global: .init(session: URLSession(configuration: configuration))
        )
        return SupabaseClient(
            supabaseURL: URL(string: "https://workout-sync.test")!,
            supabaseKey: "local-anon-key",
            options: options
        )
    }

    @MainActor
    func testWorkoutSyncStoreDoesNotApplyPreviousUsersHistoryResponse() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Old account workout", dayLabel: "Monday", startedAt: .now,
            completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        let snapshot = CompletedWorkoutSnapshot(
            id: workout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
        )
        let service = GatedCompletedWorkoutSyncService(snapshots: [snapshot])
        let store = WorkoutSyncStore(repository: repository, service: service)
        let sync = Task { await store.synchronizeCompletedWorkoutHistory() }

        while !service.requestStarted {
            await Task.yield()
        }
        repository.currentProfile.id = UUID()
        service.release()
        await sync.value

        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertEqual(service.deletionReadOwners, [snapshot.ownerID])
    }

    @MainActor
    func testWorkoutSyncStoreIgnoresHistoryOwnedByAnotherAccount() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Other account workout", dayLabel: "Monday", startedAt: .now,
            completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        let snapshot = CompletedWorkoutSnapshot(
            id: workout.id, ownerID: UUID(),
            payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
        )
        let service = MockWorkoutSyncService()
        try await service.uploadCompletedWorkout(snapshot)
        let store = WorkoutSyncStore(repository: repository, service: service)

        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertTrue(repository.completedWorkouts.isEmpty)
    }

    @MainActor
    func testWorkoutSyncStoreDoesNotApplyPreviousUsersPlanResponse() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let plan = WorkoutPlan(id: UUID(), name: "Old account plan", createdAt: .now)
        let payload = try JSONEncoder().encode(WorkoutPlanSyncPayload(
            plan: plan, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
        ))
        let document = WorkoutPlanDocument(
            id: plan.id, ownerID: repository.currentProfile.id, revision: 1,
            name: plan.name, payload: payload, updatedAt: .now
        )
        let service = GatedWorkoutPlanSyncService(documents: [document])
        let store = WorkoutSyncStore(repository: repository, service: service)
        let sync = Task { await store.synchronizeWorkoutPlans() }

        while !service.requestStarted {
            await Task.yield()
        }
        repository.currentProfile.id = UUID()
        service.release()
        await sync.value

        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
    }

    @MainActor
    func testWorkoutSyncStoreIgnoresPlanOwnedByAnotherAccount() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let plan = WorkoutPlan(id: UUID(), name: "Other account plan", createdAt: .now)
        let payload = try JSONEncoder().encode(WorkoutPlanSyncPayload(
            plan: plan, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
        ))
        let document = WorkoutPlanDocument(
            id: plan.id, ownerID: UUID(), revision: 1, name: plan.name,
            payload: payload, updatedAt: .now
        )
        let service = MockWorkoutSyncService()
        guard case .saved(_) = try await service.savePlan(document, expectedRevision: 0) else {
            return XCTFail("Expected plan fixture to be saved")
        }
        let store = WorkoutSyncStore(repository: repository, service: service)

        await store.synchronizeWorkoutPlans()

        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
    }

    @MainActor
    func testWorkoutPlanTombstoneFetchFailureNeedsAttention() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let plan = WorkoutPlan(id: UUID(), name: "Locally saved plan", createdAt: .now)
        repository.addWorkoutPlan(plan)
        service.failDeletedWorkoutPlanIDFetch = true
        let store = WorkoutSyncStore(repository: repository, service: service)

        await store.synchronizeWorkoutPlans()

        XCTAssertEqual(store.planSyncState, .needsAttention)
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == plan.id })

        await store.synchronizeWorkoutPlans()

        XCTAssertEqual(store.planSyncState, .synced)
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == plan.id })
    }

    @MainActor
    func testWorkoutSyncStoreUploadsPlannedSessionOutcomeChanges() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let plan = WorkoutPlan(id: UUID(), name: "Outcome plan", createdAt: .now)
        let phase = WorkoutPhase(id: UUID(), planID: plan.id, name: "Phase", order: 0, goal: "Training", durationWeeks: 1)
        let week = WorkoutWeek(id: UUID(), planID: plan.id, phaseID: phase.id, weekNumber: 1, title: "Week 1", notes: "")
        let session = WorkoutSession(id: UUID(), weekID: week.id, day: "Monday", name: "Lower", order: 0, notes: "")
        repository.workoutPlans = [plan]
        repository.workoutPhases = [phase]
        repository.workoutWeeks = [week]
        repository.workoutSessions = [session]

        let store = WorkoutSyncStore(repository: repository, service: service)
        await store.synchronizeWorkoutPlans()
        repository.setWorkoutSessionOutcome(session, outcome: .skipped)
        await store.synchronizeWorkoutPlans()

        let documents = try await service.plans(ownerID: repository.currentProfile.id)
        let document = try XCTUnwrap(documents.first(where: { $0.id == plan.id }))
        let payload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: document.payload)
        XCTAssertEqual(payload.sessions.first?.outcome, .skipped)
    }

    @MainActor
    func testWorkoutSyncStoreDoesNotRestoreDeletedCompletedWorkout() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workout = CompletedWorkout(
            id: UUID(),
            source: .freestyle,
            sourceSessionID: nil,
            sourcePlanID: nil,
            name: "Freestyle Workout",
            dayLabel: "Friday",
            startedAt: .now.addingTimeInterval(-600),
            completedAt: .now,
            duration: 600,
            effort: 3,
            notes: "",
            gymID: nil,
            bodyweight: nil,
            unit: .pounds,
            exercises: [],
            sets: [],
            linkedSubmissionIDs: []
        )
        let snapshot = CompletedWorkoutSnapshot(
            id: workout.id,
            ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout),
            completedAt: workout.completedAt
        )
        try await service.uploadCompletedWorkout(snapshot)

        repository.completedWorkouts = [workout]
        repository.deleteCompletedWorkout(workout)
        await store.synchronizeCompletedWorkoutHistory()

        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertFalse(repository.deletedCompletedWorkoutIDs.contains(workout.id))

        var remoteWorkout = workout
        remoteWorkout.id = UUID()
        let remoteSnapshot = CompletedWorkoutSnapshot(
            id: remoteWorkout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(remoteWorkout), completedAt: remoteWorkout.completedAt
        )
        try await service.uploadCompletedWorkout(remoteSnapshot)
        repository.completedWorkouts = [remoteWorkout]
        store.enqueueCompletedWorkout(remoteSnapshot)
        try await service.deleteCompletedWorkout(id: remoteWorkout.id, ownerID: remoteSnapshot.ownerID)
        await store.synchronizeCompletedWorkoutHistory()
        XCTAssertTrue(repository.completedWorkouts.isEmpty)
        XCTAssertTrue(repository.pendingCompletedWorkoutUploads.isEmpty)
        XCTAssertFalse(repository.deletedCompletedWorkoutIDs.contains(remoteWorkout.id))
        XCTAssertEqual(store.historySyncState, .synced)
    }

    @MainActor
    func testWorkoutSyncStoreRetainsPendingHistoryWhenDeletionReadFails() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = FailingCompletedWorkoutSyncService()
        service.shouldFailUploads = false
        service.shouldFailDeletionReads = true
        let store = WorkoutSyncStore(repository: repository, service: service)
        let workout = CompletedWorkout(
            id: UUID(), source: .freestyle, sourceSessionID: nil, sourcePlanID: nil,
            name: "Unsynced workout", dayLabel: "Today", startedAt: .now.addingTimeInterval(-600),
            completedAt: .now, duration: 600, effort: 3, notes: "", gymID: nil,
            bodyweight: nil, unit: .kilograms, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        repository.completedWorkouts = [workout]
        store.enqueueCompletedWorkout(CompletedWorkoutSnapshot(
            id: workout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(workout), completedAt: workout.completedAt
        ))
        await store.synchronizeCompletedWorkoutHistory()
        XCTAssertEqual(repository.completedWorkouts.map(\.id), [workout.id])
        XCTAssertEqual(repository.pendingCompletedWorkoutUploads.map(\.id), [workout.id])
        XCTAssertEqual(store.historySyncState, .needsAttention)
        let remote = try await service.completedWorkouts(since: nil, ownerID: repository.currentProfile.id)
        XCTAssertTrue(remote.isEmpty)
        service.shouldFailDeletionReads = false
        await store.synchronizeCompletedWorkoutHistory()
        XCTAssertTrue(repository.pendingCompletedWorkoutUploads.isEmpty)
        XCTAssertEqual(store.historySyncState, .synced)
    }

    @MainActor
    func testWorkoutSyncStoreAppliesServerPlanAndCreatesLabeledConflictCopy() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let plan = WorkoutPlan(
            id: UUID(),
            name: "Local Strength",
            createdAt: .now,
            goal: "Strength",
            notes: "",
            isActive: false
        )
        repository.addWorkoutPlan(plan)
        await store.synchronizeWorkoutPlans()

        let serverPlans = try await service.plans(ownerID: repository.currentProfile.id)
        var serverDocument = try XCTUnwrap(serverPlans.first { $0.id == plan.id })
        var serverPayload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: serverDocument.payload)
        serverPayload.plan.notes = "Server edited notes"
        serverDocument.payload = try JSONEncoder().encode(serverPayload)
        guard case let .saved(serverRevision) = try await service.savePlan(
            serverDocument,
            expectedRevision: serverDocument.revision
        ) else { return XCTFail("Expected server-side revision") }
        serverDocument = serverRevision

        var localEdit = try XCTUnwrap(repository.workoutPlans.first { $0.id == plan.id })
        localEdit.name = "Local Strength Edited"
        repository.updateWorkoutPlan(localEdit)
        await store.synchronizeWorkoutPlans()

        XCTAssertEqual(repository.workoutPlanSyncRevisions[plan.id], serverDocument.revision)
        let serverPlan = try XCTUnwrap(repository.workoutPlans.first { $0.id == plan.id })
        XCTAssertEqual(serverPlan.name, "Local Strength")
        XCTAssertEqual(serverPlan.notes, "Server edited notes")
        let conflict = try XCTUnwrap(repository.workoutPlans.first { $0.name == "Local Strength Edited (Conflict copy)" })
        XCTAssertNotEqual(conflict.id, plan.id)
        XCTAssertNotNil(repository.workoutPlanSyncRevisions[conflict.id])
        XCTAssertNotNil(repository.workoutPlanLastSyncedPayloads[conflict.id])

        let conflictID = conflict.id
        await store.synchronizeWorkoutPlans()
        let restored = DemoRepository(workoutPersistenceStore: persistence)
        await WorkoutSyncStore(repository: restored, service: service).synchronizeWorkoutPlans()
        XCTAssertEqual(repository.workoutPlans.filter { $0.name.hasSuffix("(Conflict copy)") }.map(\.id), [conflictID])
        XCTAssertEqual(restored.workoutPlans.filter { $0.name.hasSuffix("(Conflict copy)") }.map(\.id), [conflictID])
    }

    @MainActor
    func testWorkoutSyncStoreTreatsRevisionOnlyAdvanceAsNoOpAndAppliesRemoteOnlyEdit() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let plan = WorkoutPlan(id: UUID(), name: "Baseline", createdAt: .now, isActive: false)
        repository.addWorkoutPlan(plan)
        await store.synchronizeWorkoutPlans()

        let initialDocuments = try await service.plans(ownerID: repository.currentProfile.id)
        var remote = try XCTUnwrap(initialDocuments.first { $0.id == plan.id })
        guard case let .saved(revisionOnly) = try await service.savePlan(remote, expectedRevision: remote.revision) else {
            return XCTFail("Expected revision-only server advance")
        }
        await store.synchronizeWorkoutPlans()
        XCTAssertEqual(repository.workoutPlanSyncRevisions[plan.id], revisionOnly.revision)
        let noOpDocuments = try await service.plans(ownerID: repository.currentProfile.id)
        let revisionAfterNoOp = noOpDocuments.first { $0.id == plan.id }?.revision
        XCTAssertEqual(revisionAfterNoOp, revisionOnly.revision)

        var serverPayload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: revisionOnly.payload)
        serverPayload.plan.notes = "Remote-only note"
        remote = revisionOnly
        remote.payload = try JSONEncoder().encode(serverPayload)
        guard case let .saved(serverEdit) = try await service.savePlan(remote, expectedRevision: revisionOnly.revision) else {
            return XCTFail("Expected remote content edit")
        }
        await store.synchronizeWorkoutPlans()

        let applied = try XCTUnwrap(repository.workoutPlans.first { $0.id == plan.id })
        XCTAssertEqual(applied.notes, "Remote-only note")
        XCTAssertEqual(repository.workoutPlanSyncRevisions[plan.id], serverEdit.revision)
        XCTAssertEqual(repository.workoutPlans.filter { $0.name.hasSuffix("(Conflict copy)") }.count, 0)
    }

    @MainActor
    func testWorkoutSyncRetriesFailedDuplicateCopyCleanupAndPreservesReferencedCopies() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()

        func addDuplicate(of original: WorkoutPlan, active: Bool = false) -> WorkoutPlan {
            let base = WorkoutPlanSyncPayload(
                plan: original, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
            )
            let copyID = UUID()
            var copyPayload = base.conflictCopy(documentID: copyID)
            copyPayload.plan.isActive = active
            repository.workoutPlans.append(copyPayload.plan)
            return copyPayload.plan
        }

        let retryPlan = WorkoutPlan(id: UUID(), name: "Retry", createdAt: .now, isActive: false)
        repository.workoutPlans.append(retryPlan)
        let retryCopy = addDuplicate(of: retryPlan)

        let historyPlan = WorkoutPlan(id: UUID(), name: "History", createdAt: .now, isActive: false)
        repository.workoutPlans.append(historyPlan)
        let historyCopy = addDuplicate(of: historyPlan)
        let historyWorkout = CompletedWorkout(
            id: UUID(), source: .planned, sourceSessionID: nil, sourcePlanID: historyCopy.id,
            name: "Completed from conflict copy", dayLabel: "Monday", startedAt: .now.addingTimeInterval(-300),
            completedAt: .now, duration: 300, effort: 0, notes: "", gymID: nil,
            bodyweight: nil, unit: .pounds, exercises: [], sets: [], linkedSubmissionIDs: []
        )
        try await service.uploadCompletedWorkout(CompletedWorkoutSnapshot(
            id: historyWorkout.id, ownerID: repository.currentProfile.id,
            payload: try JSONEncoder().encode(historyWorkout), completedAt: historyWorkout.completedAt
        ))

        let activePlan = WorkoutPlan(id: UUID(), name: "Active", createdAt: .now, isActive: false)
        repository.workoutPlans.append(activePlan)
        let activeCopy = addDuplicate(of: activePlan, active: true)

        let uniquePlan = WorkoutPlan(id: UUID(), name: "Unique", createdAt: .now, isActive: false)
        repository.workoutPlans.append(uniquePlan)
        var uniqueCopy = addDuplicate(of: uniquePlan)
        uniqueCopy.notes = "Different training content"
        repository.updateWorkoutPlan(uniqueCopy)

        let store = WorkoutSyncStore(repository: repository, service: service)
        service.failNextPlanDeletion = true
        await store.synchronizeWorkoutPlans()
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == retryCopy.id }, "A failed cleanup must retain the local copy")
        XCTAssertEqual(store.planSyncState, .needsAttention)

        await store.synchronizeWorkoutPlans()
        XCTAssertFalse(repository.workoutPlans.contains { $0.id == retryCopy.id }, "A later sync should retry safe cleanup")
        let afterRetry = try await service.plans(ownerID: repository.currentProfile.id)
        XCTAssertFalse(afterRetry.contains { $0.id == retryCopy.id })
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == historyCopy.id }, "Remote workout history protects its source plan")
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == activeCopy.id }, "An active conflict copy must never be deleted")
        XCTAssertTrue(repository.workoutPlans.contains { $0.id == uniqueCopy.id }, "Different content must remain separate")
        XCTAssertTrue(afterRetry.contains { $0.id == historyCopy.id })
        XCTAssertTrue(afterRetry.contains { $0.id == activeCopy.id })
        XCTAssertTrue(afterRetry.contains { $0.id == uniqueCopy.id })
    }

    @MainActor
    func testWorkoutSyncPreservesPlanEditMadeWhileSaveIsAwaited() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let plan = WorkoutPlan(id: UUID(), name: "Gated", createdAt: .now, isActive: false)
        repository.workoutPlans.append(plan)
        let baseline = WorkoutPlanSyncPayload(
            plan: plan, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
        )
        let baselineData = try JSONEncoder().encode(baseline)
        let document = WorkoutPlanDocument(
            id: plan.id, ownerID: repository.currentProfile.id, revision: 1,
            name: plan.name, payload: baselineData, updatedAt: .now
        )
        let remoteService = MockWorkoutSyncService()
        guard case .saved = try await remoteService.savePlan(document, expectedRevision: 0) else {
            return XCTFail("Expected initial remote plan")
        }
        var serverEdit = document
        var serverPayload = baseline
        serverPayload.plan.notes = "Server edit"
        serverEdit.payload = try JSONEncoder().encode(serverPayload)
        guard case .saved = try await remoteService.savePlan(serverEdit, expectedRevision: 1) else {
            return XCTFail("Expected remote content edit")
        }
        repository.workoutPlanSyncRevisions[plan.id] = 1
        repository.workoutPlanLastSyncedPayloads[plan.id] = baselineData
        var firstEdit = plan
        firstEdit.notes = "First edit"
        repository.updateWorkoutPlan(firstEdit)

        let service = GatedWorkoutPlanSaveService(service: remoteService)
        let store = WorkoutSyncStore(repository: repository, service: service)
        let sync = Task { await store.synchronizeWorkoutPlans() }
        while !service.saveStarted { await Task.yield() }

        var newerEdit = firstEdit
        newerEdit.notes = "Newer edit while save was pending"
        repository.updateWorkoutPlan(newerEdit)
        service.releaseSave()
        await sync.value

        let deadline = Date.now.addingTimeInterval(2)
        var preservedCopy = false
        while Date.now < deadline {
            let plans = try await service.plans(ownerID: repository.currentProfile.id)
            let originalRemote = plans.first { $0.id == plan.id }
            let originalNotes = originalRemote.flatMap {
                try? JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: $0.payload).plan.notes
            }
            preservedCopy = plans.contains { document in
                guard document.isConflictCopy,
                      let payload = try? JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: document.payload) else { return false }
                return payload.plan.notes == newerEdit.notes
            }
            if originalNotes == "Server edit" && preservedCopy { break }
            await Task.yield()
        }
        let remotePlans = try await service.plans(ownerID: repository.currentProfile.id)
        let originalRemote = try XCTUnwrap(remotePlans.first { $0.id == plan.id })
        XCTAssertEqual(try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: originalRemote.payload).plan.notes, "Server edit")
        XCTAssertTrue(preservedCopy, "The queued follow-up sync should preserve the newer edit in a conflict copy")
        XCTAssertTrue(repository.workoutPlans.contains { $0.name == "Gated (Conflict copy)" && $0.notes == newerEdit.notes })
    }

    @MainActor
    func testWorkoutSyncDoesNotDeleteDuplicateWhenRemoteRevisionChangesDuringCleanup() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let base = WorkoutPlan(id: UUID(), name: "Stable", createdAt: .now, isActive: false)
        let basePayload = WorkoutPlanSyncPayload(
            plan: base, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
        )
        let copyPayload = basePayload.conflictCopy(documentID: UUID())
        repository.workoutPlans = [base, copyPayload.plan]
        let encoder = JSONEncoder()
        let documents = [
            WorkoutPlanDocument(
                id: base.id, ownerID: repository.currentProfile.id, revision: 4,
                name: base.name, payload: try encoder.encode(basePayload), updatedAt: .now
            ),
            WorkoutPlanDocument(
                id: copyPayload.plan.id, ownerID: repository.currentProfile.id, revision: 4,
                name: copyPayload.plan.name, payload: try encoder.encode(copyPayload), updatedAt: .now,
                isConflictCopy: true
            )
        ]
        let service = GatedWorkoutPlanCleanupService(documents: documents)
        let store = WorkoutSyncStore(repository: repository, service: service)
        let sync = Task { await store.synchronizeWorkoutPlans() }
        while !service.historyRequestStarted { await Task.yield() }

        service.advanceRevision(for: copyPayload.plan.id)
        service.releaseHistory()
        await sync.value

        XCTAssertTrue(repository.workoutPlans.contains { $0.id == copyPayload.plan.id })
        let remoteAfterRace = try await service.plans(ownerID: repository.currentProfile.id)
        XCTAssertTrue(remoteAfterRace.contains { $0.id == copyPayload.plan.id })
        XCTAssertEqual(store.planSyncState, .needsAttention)
    }

    @MainActor
    func testWorkoutSyncStopsDuplicateCleanupAfterAccountSwitch() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let ownerID = repository.currentProfile.id
        let base = WorkoutPlan(id: UUID(), name: "Account", createdAt: .now, isActive: false)
        let basePayload = WorkoutPlanSyncPayload(
            plan: base, phases: [], weeks: [], sessions: [], prescriptions: [], progression: nil
        )
        let copyPayload = basePayload.conflictCopy(documentID: UUID())
        repository.workoutPlans = [base, copyPayload.plan]
        let encoder = JSONEncoder()
        let documents = [
            WorkoutPlanDocument(
                id: base.id, ownerID: ownerID, revision: 1,
                name: base.name, payload: try encoder.encode(basePayload), updatedAt: .now
            ),
            WorkoutPlanDocument(
                id: copyPayload.plan.id, ownerID: ownerID, revision: 1,
                name: copyPayload.plan.name, payload: try encoder.encode(copyPayload), updatedAt: .now,
                isConflictCopy: true
            )
        ]
        let service = GatedWorkoutPlanCleanupService(documents: documents)
        let store = WorkoutSyncStore(repository: repository, service: service)
        let sync = Task { await store.synchronizeWorkoutPlans() }
        while !service.historyRequestStarted { await Task.yield() }

        repository.currentProfile.id = UUID()
        service.releaseHistory()
        await sync.value

        let remoteAfterSwitch = try await service.plans(ownerID: repository.currentProfile.id)
        XCTAssertTrue(remoteAfterSwitch.contains { $0.id == copyPayload.plan.id })
    }

    @MainActor
    func testWorkoutSyncRetriesFailedRemotePlanDeletion() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let service = MockWorkoutSyncService()
        let plan = WorkoutPlan(id: UUID(), name: "Remote Plan", createdAt: .now, goal: "Strength", notes: "", isActive: false)
        repository.addWorkoutPlan(plan)
        await WorkoutSyncStore(repository: repository, service: service).synchronizeWorkoutPlans()
        service.failNextPlanDeletion = true

        let store = WorkoutSyncStore(repository: repository, service: service)
        repository.deleteWorkoutPlan(plan)
        await store.deleteRemotePlan(plan.id, ownerID: repository.currentProfile.id)

        XCTAssertEqual(repository.pendingRemoteWorkoutPlanDeletions, Set([plan.id]))
        let restoredRepository = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(restoredRepository.pendingRemoteWorkoutPlanDeletions, Set([plan.id]))
        await WorkoutSyncStore(repository: restoredRepository, service: service).synchronizeWorkoutPlans()
        XCTAssertTrue(restoredRepository.pendingRemoteWorkoutPlanDeletions.isEmpty)
        let remainingPlans = try await service.plans(ownerID: restoredRepository.currentProfile.id)
        XCTAssertFalse(remainingPlans.contains { $0.id == plan.id })
    }

    @MainActor
    func testWorkoutSyncStoreDoesNotClearTheNextAccountsPlanQueueAfterAccountSwitch() async {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = GatedWorkoutPlanDeletionService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let previousAccountPlanID = UUID()
        let nextAccountPlanID = UUID()

        let ownerID = repository.currentProfile.id
        let deletion = Task { await store.deleteRemotePlan(previousAccountPlanID, ownerID: ownerID) }
        while !service.requestStarted {
            await Task.yield()
        }
        repository.currentProfile.id = UUID()
        repository.pendingRemoteWorkoutPlanDeletions = [nextAccountPlanID]
        service.release()
        await deletion.value

        XCTAssertEqual(repository.pendingRemoteWorkoutPlanDeletions, Set([nextAccountPlanID]))
    }

    func testWorkoutSyncUsesTheValidatedAccountForUploadAndDelete() async throws {
        let ownerID = UUID()
        let storage = InMemorySupabaseAuthStorage()
        let storageKey = "workout-sync-test"
        let signedIn = Session(
            accessToken: "offline-owner-token", tokenType: "bearer", expiresIn: 3_600,
            expiresAt: Date.now.addingTimeInterval(3_600).timeIntervalSince1970,
            refreshToken: "offline-refresh-token",
            user: User(id: ownerID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                       createdAt: .now, updatedAt: .now)
        )
        try storage.store(key: storageKey, value: JSONEncoder().encode(signedIn))
        let client = SupabaseClient(
            supabaseURL: try XCTUnwrap(URL(string: "https://workout-sync.example.test")),
            supabaseKey: "offline-public-key",
            options: SupabaseClientOptions(auth: .init(
                storage: storage, storageKey: storageKey,
                autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
        let nextOwnerID = UUID()
        var nextSession = signedIn
        nextSession.user.id = nextOwnerID
        nextSession.accessToken = "offline-next-owner-token"
        let switchesSession = try JSONEncoder().encode(nextSession)
        let transport = WorkoutSyncRequestCapture()
        let service = SupabaseWorkoutSyncService(client: client) { request in
            // Advancing auth at the raw transport boundary must not change this operation's request.
            try storage.store(key: storageKey, value: switchesSession)
            return try await transport.fetch(request)
        }
        let snapshot = CompletedWorkoutSnapshot(id: UUID(), ownerID: ownerID, payload: Data(), completedAt: .now)

        try await service.uploadCompletedWorkout(snapshot)
        let accountDuringUpload = try await client.auth.session.user.id
        XCTAssertEqual(accountDuringUpload, nextOwnerID)
        do {
            try await service.deleteCompletedWorkout(id: snapshot.id, ownerID: ownerID)
            XCTFail("Expected the operation to reject a different initiating account")
        } catch let error as LiftRankServiceError {
            XCTAssertEqual(error, .sessionExpired)
        }
        try storage.store(key: storageKey, value: JSONEncoder().encode(signedIn))
        let deleted = try await service.deletePlan(id: snapshot.id, ownerID: ownerID)
        XCTAssertTrue(deleted)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer offline-owner-token", "Bearer offline-owner-token"])
        XCTAssertEqual(requests.last?.url?.lastPathComponent, "delete_own_workout_plan")
        let body = try XCTUnwrap(requests.first?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sentOwner = (payload["owner_id"] as? String).flatMap(UUID.init(uuidString:))
        XCTAssertEqual(sentOwner, snapshot.ownerID)

        // A deletion-marker read keeps the same authorized session for subsequent pages.
        try storage.store(key: storageKey, value: JSONEncoder().encode(signedIn))
        let markers = try await service.workoutPlanDeletionIDs(ownerID: ownerID)
        XCTAssertEqual(markers.count, 200)
        let markerRequests = await transport.requests.dropFirst(2)
        XCTAssertEqual(markerRequests.count, 2)
        XCTAssertTrue(markerRequests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer offline-owner-token"
        })
    }

    func testRemotePlanDeletionKeepsOnlyTheUnsyncedEditsAsAConflictCopy() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let service = MockWorkoutSyncService()
        let store = WorkoutSyncStore(repository: repository, service: service)
        let ownerID = repository.currentProfile.id
        let unchanged = WorkoutPlan(id: UUID(), name: "Unchanged", createdAt: .now, isActive: false)
        let modified = WorkoutPlan(id: UUID(), name: "Changed locally", createdAt: .now, isActive: false)
        let retained = WorkoutPlan(id: UUID(), name: "Still on server", createdAt: .now, isActive: false)
        for plan in [unchanged, modified, retained] { repository.addWorkoutPlan(plan) }
        await store.synchronizeWorkoutPlans()
        let editedIndex = try XCTUnwrap(repository.workoutPlans.firstIndex { $0.id == modified.id })
        repository.workoutPlans[editedIndex].notes = "Unsynced note"
        _ = try await service.deletePlan(id: unchanged.id, ownerID: ownerID)
        _ = try await service.deletePlan(id: modified.id, ownerID: ownerID)

        await store.synchronizeWorkoutPlans()
        await store.synchronizeWorkoutPlans()

        let plans = repository.workoutPlans
        XCTAssertFalse(plans.contains { $0.id == unchanged.id || $0.id == modified.id })
        XCTAssertTrue(plans.contains { $0.id == retained.id })
        let copies = plans.filter { $0.name == "Changed locally (Conflict copy)" }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(copies.first?.notes, "Unsynced note")
        XCTAssertEqual(copies.first?.isActive, false)
        XCTAssertNil(repository.workoutPlanSyncRevisions[modified.id])
        XCTAssertNil(repository.workoutPlanLastSyncedPayloads[unchanged.id])
        let remote = try await service.plans(ownerID: ownerID)
        XCTAssertFalse(remote.contains { $0.id == unchanged.id || $0.id == modified.id })
        XCTAssertTrue(remote.contains { $0.id == copies.first?.id })
    }

    func testWorkoutPlanDeleteWaitsForAnInFlightFirstSave() async throws {
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let ownerID = repository.currentProfile.id
        let remote = MockWorkoutSyncService()
        let service = GatedWorkoutPlanSaveService(service: remote)
        let store = WorkoutSyncStore(repository: repository, service: service)
        let plan = WorkoutPlan(id: UUID(), name: "Delete during upload", createdAt: .now, isActive: false)
        repository.addWorkoutPlan(plan)

        let sync = Task { await store.synchronizeWorkoutPlans() }
        let startDeadline = Date.now.addingTimeInterval(2)
        while !service.saveStarted, Date.now < startDeadline { await Task.yield() }
        guard service.saveStarted else {
            sync.cancel()
            return XCTFail("Expected the first plan upload to start")
        }
        repository.deleteWorkoutPlan(plan)
        store.forgetPlan(plan.id, pendingRemoteDeletion: true)
        await store.deleteRemotePlan(plan.id, ownerID: ownerID)
        let retainedDeleteIntent = repository.pendingRemoteWorkoutPlanDeletions.contains(plan.id)
        service.releaseSave()
        await sync.value
        XCTAssertTrue(retainedDeleteIntent)

        let finishDeadline = Date.now.addingTimeInterval(2)
        while repository.pendingRemoteWorkoutPlanDeletions.contains(plan.id), Date.now < finishDeadline {
            await Task.yield()
        }
        let documents = try await remote.plans(ownerID: ownerID)
        let markers = try await remote.workoutPlanDeletionIDs(ownerID: ownerID)
        XCTAssertFalse(repository.pendingRemoteWorkoutPlanDeletions.contains(plan.id))
        XCTAssertFalse(repository.workoutPlans.contains { $0.id == plan.id })
        XCTAssertFalse(documents.contains { $0.id == plan.id })
        XCTAssertTrue(markers.contains(plan.id))
    }

    func testUnconfirmedPlanDeleteSurvivesRelaunchAndRemovesALateSave() async throws {
        let persistence = InMemoryWorkoutPersistenceStore()
        let repository = DemoRepository(workoutPersistenceStore: persistence)
        let ownerID = repository.currentProfile.id
        let remote = MockWorkoutSyncService()
        let service = GatedWorkoutPlanSaveService(service: remote)
        service.firstSaveTimesOut = true
        let store = WorkoutSyncStore(repository: repository, service: service)
        let plan = WorkoutPlan(id: UUID(), name: "Late upload", createdAt: .now, isActive: false)
        repository.addWorkoutPlan(plan)

        let sync = Task { await store.synchronizeWorkoutPlans() }
        let startDeadline = Date.now.addingTimeInterval(2)
        while !service.saveStarted, Date.now < startDeadline { await Task.yield() }
        guard let delayed = service.firstSavedDocument else {
            sync.cancel()
            return XCTFail("Expected an upload waiting for a response")
        }
        repository.deleteWorkoutPlan(plan)
        store.forgetPlan(plan.id, pendingRemoteDeletion: true)
        await store.deleteRemotePlan(plan.id, ownerID: ownerID)
        service.releaseSave()
        await sync.value

        let finishDeadline = Date.now.addingTimeInterval(2)
        while service.deleteAttempts == 0 || store.planSyncState == .syncing {
            guard Date.now < finishDeadline else { return XCTFail("Expected deletion reconciliation") }
            await Task.yield()
        }
        XCTAssertEqual(service.deleteAttempts, 1)
        XCTAssertEqual(repository.pendingRemoteWorkoutPlanDeletions, [plan.id])
        let initialMarkers = try await remote.workoutPlanDeletionIDs(ownerID: ownerID)
        XCTAssertTrue(initialMarkers.isEmpty)
        repository.persistWorkoutSnapshot()

        let reopened = DemoRepository(workoutPersistenceStore: persistence)
        XCTAssertEqual(reopened.pendingRemoteWorkoutPlanDeletions, [plan.id])
        _ = try await remote.savePlan(delayed, expectedRevision: 0)
        await WorkoutSyncStore(repository: reopened, service: remote).synchronizeWorkoutPlans()

        let markers = try await remote.workoutPlanDeletionIDs(ownerID: ownerID)
        XCTAssertTrue(markers.contains(plan.id))
        XCTAssertTrue(reopened.pendingRemoteWorkoutPlanDeletions.isEmpty)
        XCTAssertFalse(reopened.workoutPlans.contains { $0.id == plan.id })
    }

    func testCompletedWorkoutUploadIsIdempotentAndRejectsSeededData() async throws {
        let service = MockWorkoutSyncService()
        let snapshot = CompletedWorkoutSnapshot(
            id: UUID(), ownerID: session.userID, payload: Data("workout".utf8), completedAt: .now
        )
        try await service.uploadCompletedWorkout(snapshot)
        try await service.uploadCompletedWorkout(snapshot)
        let firstUpload = try await service.completedWorkouts(since: nil, ownerID: session.userID)
        XCTAssertEqual(firstUpload.count, 1)

        var seeded = snapshot
        seeded.id = UUID()
        seeded.isSeededDemoData = true
        try await service.uploadCompletedWorkout(seeded)
        let afterSeededUpload = try await service.completedWorkouts(since: nil, ownerID: session.userID)
        XCTAssertEqual(afterSeededUpload.count, 1)
    }

    private let session = AccountSession(
        userID: UUID(uuidString: "90000000-0000-0000-0000-000000000001")!,
        email: "member@example.test",
        expiresAt: .now.addingTimeInterval(3600)
    )

    private func makeState(
        session: AccountSession?,
        onboardingCompleted: Bool,
        hasCurrentLegalAcceptance: Bool = true,
        includesLiftService: Bool = false
    ) -> AppState {
        makeState(
            authentication: TestAuthenticationService(session: session),
            onboardingCompleted: onboardingCompleted,
            hasCurrentLegalAcceptance: hasCurrentLegalAcceptance,
            includesLiftService: includesLiftService
        )
    }

    private func makeState(
        authentication: any AuthenticationService,
        onboardingCompleted: Bool,
        hasCurrentLegalAcceptance: Bool = true,
        includesLiftService: Bool = false,
        profileError: Error? = nil,
        notifications: (any NotificationService)? = nil,
        deletion: (any AccountDeletionService)? = nil
    ) -> AppState {
        let repository = DemoRepository()
        let profile = TestProfileService(profile: AuthenticatedProfile(
            id: session.userID, username: "member_test", displayName: "Member Test", bio: "",
            avatarPath: nil, onboardingCompleted: onboardingCompleted, preferredUnit: .pounds,
            birthDate: nil, sexCategory: .male, heightCentimeters: nil, city: nil, region: nil,
            countryCode: nil, yearsExperience: nil, experienceLevel: .beginner,
            privacy: ProfilePrivacySettings()
        ))
        profile.authenticatedProfileError = profileError
        return AppState(repository: repository, serviceContainer: AppServiceContainer(
            authentication: authentication,
            profile: profile,
            gyms: MockGymService(repository: repository),
            gymMemberships: MockGymMembershipService(repository: repository),
            exercises: MockExerciseCatalogService(),
            lifts: includesLiftService ? MockLiftService(repository: repository) : nil,
            notifications: notifications,
            legalAcceptances: TestLegalAcceptanceService(userID: session.userID, accepted: hasCurrentLegalAcceptance),
            accountDeletion: deletion
        ))
    }
}

@MainActor
private struct FailingGymService: GymService {
    func gyms() async throws -> [Gym] {
        throw LiftRankServiceError.server("Simulated gym refresh failure")
    }

    func memberships() async throws -> [GymMembershipRecord] {
        throw LiftRankServiceError.server("Simulated membership refresh failure")
    }
}

@MainActor
private final class GatedGymService: GymService {
    var requestStarted = false
    private let gym: Gym
    private var continuation: CheckedContinuation<[Gym], Never>?

    init(gym: Gym) {
        self.gym = gym
    }

    func gyms() async throws -> [Gym] {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func memberships() async throws -> [GymMembershipRecord] { [] }

    func release() {
        continuation?.resume(returning: [gym])
        continuation = nil
    }
}

@MainActor
private final class GatedBlockService: SocialService {
    func friendRequests() async throws -> [FriendRequest] { [] }
    func requestFriendship(userID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func respondToFriendship(id: UUID, accept: Bool) async throws { throw LiftRankServiceError.configurationMissing }
    let blockedID: UUID
    var requestStarted = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(blockedID: UUID) {
        self.blockedID = blockedID
    }

    func searchProfiles(query: String, limit: Int) async throws -> [PublicProfileCard] { [] }

    func block(userID: UUID) async throws {
        requestStarted = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func unblock(userID: UUID) async throws {}

    func blocks() async throws -> [UserBlockRecord] {
        [UserBlockRecord(blockerID: UUID(), blockedID: blockedID, createdAt: .now)]
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class GatedFailingBlocksService: SocialService {
    func friendRequests() async throws -> [FriendRequest] { [] }
    func requestFriendship(userID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func respondToFriendship(id: UUID, accept: Bool) async throws { throw LiftRankServiceError.configurationMissing }
    var requestStarted = false
    var shouldGate = false
    let returnedBlocks = [UserBlockRecord(blockerID: UUID(), blockedID: UUID(), createdAt: .now)]
    private var continuation: CheckedContinuation<[UserBlockRecord], Error>?

    func searchProfiles(query: String, limit: Int) async throws -> [PublicProfileCard] { [] }
    func block(userID: UUID) async throws {}
    func unblock(userID: UUID) async throws {}

    func blocks() async throws -> [UserBlockRecord] {
        guard shouldGate else { return returnedBlocks }
        requestStarted = true
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func releaseWithFailure() {
        continuation?.resume(throwing: LiftRankServiceError.server("Simulated blocks refresh failure"))
        continuation = nil
    }
}

@MainActor
private final class GatedAthleteSearchService: SocialService {
    func friendRequests() async throws -> [FriendRequest] { [] }
    func requestFriendship(userID: UUID) async throws { throw LiftRankServiceError.configurationMissing }
    func respondToFriendship(id: UUID, accept: Bool) async throws { throw LiftRankServiceError.configurationMissing }
    let card: PublicProfileCard
    var requestStarted = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(card: PublicProfileCard) {
        self.card = card
    }

    func searchProfiles(query: String, limit: Int) async throws -> [PublicProfileCard] {
        requestStarted = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        return [card]
    }

    func block(userID: UUID) async throws {}
    func unblock(userID: UUID) async throws {}
    func blocks() async throws -> [UserBlockRecord] { [] }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class FailingWorkoutPersistenceStore: WorkoutPersistenceStore {
    private let writeError = NSError(
        domain: "WorkoutPersistenceTests",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Simulated write failure"]
    )

    var loadError: String? { nil }
    func loadSnapshot() -> WorkoutPersistenceSnapshot? { nil }
    func saveSnapshot(_ snapshot: WorkoutPersistenceSnapshot) throws { throw writeError }
    func saveSnapshotWithoutBlockingUI(_ snapshot: WorkoutPersistenceSnapshot) async throws { throw writeError }
    func legacyWorkoutRecords() -> [LegacyWorkoutRecordValue] { [] }
    func reset() {}
}

@MainActor
private final class CountingWorkoutPersistenceStore: WorkoutPersistenceStore {
    private let writeError = NSError(
        domain: "WorkoutPersistenceTests",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Simulated write failure"]
    )

    var loadError: String? { nil }
    private(set) var saveCount = 0
    var failNextSave = false

    func loadSnapshot() -> WorkoutPersistenceSnapshot? { nil }

    func saveSnapshot(_ snapshot: WorkoutPersistenceSnapshot) throws {
        saveCount += 1
        guard failNextSave else { return }
        failNextSave = false
        throw writeError
    }

    func legacyWorkoutRecords() -> [LegacyWorkoutRecordValue] { [] }
    func reset() { saveCount = 0 }
}

@MainActor
private final class GatedCompletedWorkoutUploadService: WorkoutSyncService {
    var pauseUploads = true
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    var requestStarted = false
    private var snapshots: [CompletedWorkoutSnapshot] = []
    private var continuation: CheckedContinuation<Void, Never>?

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { [] }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool { true }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] { snapshots }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {
        requestStarted = true
        if pauseUploads {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.append(snapshot)
    }
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {}

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class FailingCompletedWorkoutSyncService: WorkoutSyncService {
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    var shouldFailDeletionReads = false
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> {
        if shouldFailDeletionReads { throw LiftRankServiceError.server("Deletion history unavailable") }
        return []
    }
    var shouldFailUploads = true
    private var snapshots: [CompletedWorkoutSnapshot] = []

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { [] }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool { true }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        snapshots.filter { since == nil || $0.completedAt > since! }
    }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {
        if shouldFailUploads { throw LiftRankServiceError.server("Sync failed") }
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.append(snapshot)
    }
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws { snapshots.removeAll { $0.id == id } }
}

@MainActor
private final class GatedCompletedWorkoutSyncService: WorkoutSyncService {
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    private(set) var deletionReadOwners: [UUID] = []
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> {
        deletionReadOwners.append(ownerID)
        return []
    }
    var requestStarted = false
    private let snapshotsToReturn: [CompletedWorkoutSnapshot]
    private var continuation: CheckedContinuation<[CompletedWorkoutSnapshot], Never>?

    init(snapshots: [CompletedWorkoutSnapshot]) {
        snapshotsToReturn = snapshots
    }

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { [] }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool { true }

    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        continuation?.resume(returning: snapshotsToReturn)
        continuation = nil
    }

    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {}
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {}
}

private final class WorkoutSyncMockAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }

    func retrieve(key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func remove(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: key)
    }
}

private final class WorkoutSyncMockURLProtocol: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var storedRequests: [URLRequest] = []

        var requests: [URLRequest] {
            lock.lock()
            defer { lock.unlock() }
            return storedRequests
        }

        func append(_ request: URLRequest) {
            lock.lock()
            defer { lock.unlock() }
            storedRequests.append(request)
        }

        fileprivate struct Response: @unchecked Sendable {
            let statusCode: Int
            let body: Data
        }

        private var responses: [Response] = []

        func enqueueResponses(_ responses: [Data]) {
            lock.lock()
            defer { lock.unlock() }
            self.responses = responses.map { Response(statusCode: 200, body: $0) }
        }

        func enqueueHTTPResponses(_ responses: [(Int, Data)]) {
            lock.lock()
            defer { lock.unlock() }
            self.responses = responses.map { Response(statusCode: $0.0, body: $0.1) }
        }

        fileprivate func nextResponse() -> Response {
            lock.lock()
            defer { lock.unlock() }
            guard !responses.isEmpty else { return Response(statusCode: 200, body: Data("[]".utf8)) }
            return responses.removeFirst()
        }

        func reset() {
            lock.lock()
            defer { lock.unlock() }
            storedRequests.removeAll()
            responses.removeAll()
        }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.append(request)
        let nextResponse = Self.state.nextResponse()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: nextResponse.statusCode, httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "application/json",
                "X-Supabase-Api-Version": "2024-01-01"
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: nextResponse.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class GatedWorkoutPlanSyncService: WorkoutSyncService {
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    var requestStarted = false
    private(set) var historyRequestStarted = false
    private let documentsToReturn: [WorkoutPlanDocument]
    private let snapshotsToReturn: [CompletedWorkoutSnapshot]
    private var continuation: CheckedContinuation<[WorkoutPlanDocument], Never>?

    init(documents: [WorkoutPlanDocument], snapshots: [CompletedWorkoutSnapshot] = []) {
        documentsToReturn = documents
        snapshotsToReturn = snapshots
    }

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] {
        requestStarted = true
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        continuation?.resume(returning: documentsToReturn)
        continuation = nil
    }

    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        var saved = document
        saved.revision = expectedRevision + 1
        return .saved(saved)
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool { true }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        historyRequestStarted = true
        return snapshotsToReturn
    }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {}
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {}
}

@MainActor
private final class GatedWorkoutPlanSaveService: WorkoutSyncService {
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { try await service.completedWorkoutDeletionIDs(ownerID: ownerID) }
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { try await service.workoutPlanDeletionIDs(ownerID: ownerID) }
    private let service: MockWorkoutSyncService
    private var saveContinuation: CheckedContinuation<Void, Never>?
    private var didGateSave = false
    private(set) var saveStarted = false
    private(set) var firstSavedDocument: WorkoutPlanDocument?
    private(set) var deleteAttempts = 0
    var firstSaveTimesOut = false

    init(service: MockWorkoutSyncService) { self.service = service }

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { try await service.plans(ownerID: ownerID) }

    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        if !didGateSave {
            didGateSave = true
            saveStarted = true
            firstSavedDocument = document
            await withCheckedContinuation { saveContinuation = $0 }
            if firstSaveTimesOut { throw LiftRankServiceError.networkUnavailable }
        }
        return try await service.savePlan(document, expectedRevision: expectedRevision)
    }

    func releaseSave() {
        saveContinuation?.resume()
        saveContinuation = nil
    }

    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool {
        deleteAttempts += 1
        return try await service.deletePlan(id: id, ownerID: ownerID)
    }
    func deleteDuplicatePlan(_ document: WorkoutPlanDocument) async throws -> Bool {
        try await service.deleteDuplicatePlan(document)
    }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        try await service.completedWorkouts(since: since, ownerID: ownerID)
    }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {
        try await service.uploadCompletedWorkout(snapshot)
    }
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws { try await service.deleteCompletedWorkout(id: id, ownerID: ownerID) }
}

@MainActor
private final class GatedWorkoutPlanCleanupService: WorkoutSyncService {
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    private var documents: [WorkoutPlanDocument]
    private let snapshots: [CompletedWorkoutSnapshot]
    private var historyContinuation: CheckedContinuation<[CompletedWorkoutSnapshot], Never>?
    private(set) var historyRequestStarted = false

    init(documents: [WorkoutPlanDocument], snapshots: [CompletedWorkoutSnapshot] = []) {
        self.documents = documents
        self.snapshots = snapshots
    }

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { documents }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool {
        documents.removeAll { $0.id == id }
        return true
    }
    func deleteDuplicatePlan(_ document: WorkoutPlanDocument) async throws -> Bool {
        guard let current = documents.first(where: { $0.id == document.id }),
              current.ownerID == document.ownerID, current.revision == document.revision else { return false }
        documents.removeAll { $0.id == document.id }
        return true
    }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] {
        historyRequestStarted = true
        return await withCheckedContinuation { historyContinuation = $0 }
    }
    func releaseHistory() {
        historyContinuation?.resume(returning: snapshots)
        historyContinuation = nil
    }
    func advanceRevision(for id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].revision += 1
    }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {}
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {}
}

@MainActor
private final class GatedWorkoutPlanDeletionService: WorkoutSyncService {
    func workoutPlanDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    func completedWorkoutDeletionIDs(ownerID: UUID) async throws -> Set<UUID> { [] }
    var requestStarted = false
    private var continuation: CheckedContinuation<Void, Never>?

    func plans(ownerID: UUID) async throws -> [WorkoutPlanDocument] { [] }
    func savePlan(_ document: WorkoutPlanDocument, expectedRevision: Int) async throws -> WorkoutSyncResult {
        throw LiftRankServiceError.configurationMissing
    }
    func deletePlan(id: UUID, ownerID: UUID) async throws -> Bool {
        requestStarted = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        return true
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
    func completedWorkouts(since: Date?, ownerID: UUID) async throws -> [CompletedWorkoutSnapshot] { [] }
    func uploadCompletedWorkout(_ snapshot: CompletedWorkoutSnapshot) async throws {}
    func deleteCompletedWorkout(id: UUID, ownerID: UUID) async throws {}
}

@MainActor
private struct TestLegalAcceptanceService: LegalAcceptanceService {
    let userID: UUID
    let accepted: Bool

    func acceptances() async throws -> [LegalAcceptanceRecord] {
        guard accepted else { return [] }
        return LegalDocument.current.map {
            LegalAcceptanceRecord(
                id: UUID(), userID: userID, documentKind: $0.kind.rawValue,
                documentVersion: $0.version, acceptedAt: .now
            )
        }
    }

    func accept(documents: [LegalDocument]) async throws {}
}

@MainActor
private final class TestAuthenticationService: AuthenticationService {
    var isConfigured: Bool { true }
    var isDemoMode: Bool { false }
    var session: AccountSession?
    let restoreError: Error?
    var restoreRequest: (() async throws -> AccountSession?)?
    var callbackError: Error?
    var passwordError: Error?
    var requiresEmailConfirmation = false
    var resendConfirmationError: Error?
    private(set) var callbackURLs: [URL] = []
    private(set) var updatedPasswords: [String] = []
    private(set) var signUpEmails: [String] = []
    private(set) var resentConfirmationEmails: [String] = []
    func handleAuthCallback(_ url: URL) async throws -> AccountSession {
        callbackURLs.append(url)
        if let callbackError { throw callbackError }
        return try XCTUnwrap(session)
    }
    func updatePassword(_ password: String) async throws {
        updatedPasswords.append(password)
        if let passwordError { throw passwordError }
    }
    init(session: AccountSession?, restoreError: Error? = nil) {
        self.session = session
        self.restoreError = restoreError
    }
    func restoreSession() async throws -> AccountSession? {
        if let restoreRequest { return try await restoreRequest() }
        if let restoreError { throw restoreError }
        return requiresEmailConfirmation ? nil : session
    }
    func signUp(email: String, password: String) async throws -> AccountSession {
        signUpEmails.append(email)
        return try XCTUnwrap(session)
    }
    func resendConfirmation(email: String) async throws {
        resentConfirmationEmails.append(email)
        if let resendConfirmationError { throw resendConfirmationError }
    }
    func signIn(email: String, password: String) async throws -> AccountSession { try XCTUnwrap(session) }
    func requestPasswordReset(email: String) async throws {}
    func signInDemo() async throws -> UserProfile { MockData.demoProfile }
    func signOut() async throws { session = nil }
}

@MainActor
private final class TestProfileService: ProfileService {
    var profile: AuthenticatedProfile
    var authenticatedProfileError: Error?
    var holdAuthenticatedProfile = false
    private(set) var authenticatedProfileStarted = false
    private var authenticatedProfileRelease: CheckedContinuation<Void, Never>?
    var saveProfileResponse: AuthenticatedProfile?
    var saveProfileError: Error?
    var saveSettingsResponse: AuthenticatedProfile?
    var saveSettingsError: Error?
    var holdSettingsSave = false
    private(set) var settingsSaveStarted = false
    private var settingsSaveRelease: CheckedContinuation<Void, Never>?
    private(set) var settingsSaveRequests: [(settings: ProfileSettingsSnapshot, expected: ProfileSettingsSnapshot)] = []
    private(set) var lastSavedProfileDraft: ProfileDraft?
    var avatarDownload: ProfileAvatarDownload?
    var uploadedAvatarReturnPath: String?
    private(set) var saveProfileCount = 0
    private(set) var usernameChangeCount = 0
    private(set) var updateProfileCount = 0
    private(set) var uploadedAvatarPaths: [String] = []
    private(set) var downloadedAvatarPaths: [String] = []
    private(set) var removedAvatarPaths: [String?] = []
    private(set) var savedBodyweightEntries: [BodyweightEntry] = []
    var bodyweightSyncError: Error?
    private(set) var bodyweightReadOwners: [UUID] = []
    var remoteBodyweightEntries: [BodyweightEntry]?
    var bodyweightFetchHandler: (@MainActor (UUID) async throws -> [BodyweightEntry])?
    var publicLinkHandler: (@MainActor (UUID, UUID) -> Bool)?
    var profileCardHandler: (@MainActor (UUID, UUID?) async throws -> PublicProfileCard)?
    var bodyweightSaveError: Error?
    var bodyweightDeleteError: Error?
    private(set) var deletedBodyweightIDs: [UUID] = []
    var holdBodyweightSave = false
    private(set) var bodyweightSaveStarted = false
    private var bodyweightSaveRelease: CheckedContinuation<Void, Never>?
    var holdAvatarUpload = false
    private(set) var avatarUploadStarted = false
    private var avatarUploadRelease: CheckedContinuation<Void, Never>?
    var holdAvatarDownload = false
    private(set) var avatarDownloadStarted = false
    private var avatarDownloadRelease: CheckedContinuation<Void, Never>?
    init(profile: AuthenticatedProfile) { self.profile = profile }
    func authenticatedProfile() async throws -> AuthenticatedProfile {
        if let authenticatedProfileError { throw authenticatedProfileError }
        if holdAuthenticatedProfile {
            authenticatedProfileStarted = true
            await withCheckedContinuation { continuation in
                authenticatedProfileRelease = continuation
            }
        }
        return profile
    }
    func releaseAuthenticatedProfile() {
        authenticatedProfileRelease?.resume()
        authenticatedProfileRelease = nil
    }
    func saveSettings(_ settings: ProfileSettingsSnapshot, expected: ProfileSettingsSnapshot) async throws -> AuthenticatedProfile {
        settingsSaveRequests.append((settings: settings, expected: expected))
        if let saveSettingsError { throw saveSettingsError }
        if holdSettingsSave {
            settingsSaveStarted = true
            await withCheckedContinuation { continuation in
                settingsSaveRelease = continuation
            }
        }
        if let saveSettingsResponse { profile = saveSettingsResponse }
        return profile
    }
    func releaseSettingsSave() {
        settingsSaveRelease?.resume()
        settingsSaveRelease = nil
    }
    func saveProfile(_ draft: ProfileDraft) async throws -> AuthenticatedProfile {
        saveProfileCount += 1
        lastSavedProfileDraft = draft
        if let saveProfileError { throw saveProfileError }
        profile.displayName = draft.displayName
        profile.bio = draft.bio
        profile.preferredUnit = draft.preferredUnit
        profile.birthDate = draft.birthDate
        profile.sexCategory = draft.sexCategory
        profile.heightCentimeters = draft.heightCentimeters
        profile.bodyweightPounds = draft.bodyweightPounds
        profile.cityID = draft.cityID
        profile.city = draft.city
        profile.region = draft.region
        profile.countryCode = draft.countryCode
        profile.yearsExperience = draft.yearsExperience
        profile.experienceLevel = draft.experienceLevel
        profile.avatarPath = draft.avatarPath
        profile.privacy = draft.privacy
        profile.onboardingCompleted = draft.completesOnboarding
        if let saveProfileResponse {
            profile = saveProfileResponse
        }
        return profile
    }
    func changeUsername(currentUsername: String, newUsername: String) async throws -> String {
        usernameChangeCount += 1
        guard profile.username.caseInsensitiveCompare(currentUsername) == .orderedSame else {
            throw LiftRankServiceError.sessionExpired
        }
        let normalized = newUsername.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard normalized.range(of: "^[a-z0-9_]{3,24}$", options: .regularExpression) != nil else {
            throw LiftRankServiceError.invalidInput("Use 3–24 lowercase letters, numbers, or underscores.")
        }
        profile.username = normalized
        return normalized
    }
    func hasPublicProfileLink(userID: UUID, viewerID: UUID) async throws -> Bool {
        publicLinkHandler?(userID, viewerID) ?? false
    }
    func profileCard(userID: UUID, viewerID: UUID?) async throws -> PublicProfileCard {
        if let profileCardHandler { return try await profileCardHandler(userID, viewerID) }
        return PublicProfileCard(id: userID, username: profile.username, displayName: profile.displayName, bio: profile.bio, avatarPath: nil, ageBand: nil, sexCategory: profile.sexCategory, city: nil, region: nil, countryCode: nil, primaryGymID: nil, primaryGymName: nil, bodyweightPounds: nil, bodyweightLastUpdatedAt: nil)
    }
    func sharedWorkoutStats(userID: UUID) async throws -> SharedWorkoutStats? { nil }
    func recordFriendWorkoutStart(workoutID: UUID, ownerID: UUID) async throws {}
    func recordFriendTopLift(liftID: UUID) async throws {}
    func friendTrainingActivity() async throws -> [FriendTrainingActivity] { [] }
    func currentProfile() async throws -> UserProfile { MockData.demoProfile }
    func updateProfile(_ profile: UserProfile) async throws -> UserProfile {
        updateProfileCount += 1
        var savedProfile = profile
        savedProfile.username = self.profile.username
        self.profile.displayName = profile.displayName
        self.profile.avatarPath = profile.avatarPath
        self.profile.preferredUnit = profile.preferredUnit
        self.profile.sexCategory = profile.sexCategory
        self.profile.heightCentimeters = profile.heightInches * 2.54
        self.profile.bodyweightPounds = profile.bodyweightPounds
        self.profile.cityID = profile.cityID
        self.profile.city = profile.city
        self.profile.region = profile.state
        self.profile.yearsExperience = profile.yearsExperience
        self.profile.experienceLevel = profile.experienceLevel
        self.profile.privacy.bodyweightAudience = profile.hideBodyweight ? .privateProfile : .publicProfile
        return savedProfile
    }
    func uploadProfileAvatar(avatarPath: String, fullImageURL: URL, thumbnailURL: URL) async throws -> String {
        uploadedAvatarPaths.append(avatarPath)
        if holdAvatarUpload {
            avatarUploadStarted = true
            await withCheckedContinuation { continuation in
                avatarUploadRelease = continuation
            }
        }
        return uploadedAvatarReturnPath ?? avatarPath
    }
    func releaseAvatarUpload() {
        avatarUploadRelease?.resume()
        avatarUploadRelease = nil
    }
    func downloadProfileAvatar(avatarPath: String) async throws -> ProfileAvatarDownload? {
        downloadedAvatarPaths.append(avatarPath)
        if holdAvatarDownload {
            avatarDownloadStarted = true
            await withCheckedContinuation { continuation in
                avatarDownloadRelease = continuation
            }
        }
        return avatarDownload
    }
    func releaseAvatarDownload() {
        avatarDownloadRelease?.resume()
        avatarDownloadRelease = nil
    }
    func removeProfileAvatar(avatarPath: String?) async throws {
        removedAvatarPaths.append(avatarPath)
    }
    func fetchBodyweightHistory(ownerID: UUID) async throws -> BodyweightHistorySnapshot {
        bodyweightReadOwners.append(ownerID)
        if let bodyweightSyncError { throw bodyweightSyncError }
        let weight = profile.bodyweightPounds
        let entries: [BodyweightEntry]
        if let bodyweightFetchHandler { entries = try await bodyweightFetchHandler(ownerID) }
        else { entries = remoteBodyweightEntries ?? savedBodyweightEntries }
        return BodyweightHistorySnapshot(entries: entries, currentPounds: weight)
    }
    func saveBodyweightEntry(_ entry: BodyweightEntry, original: BodyweightEntry?, ownerID: UUID) async throws {
        if holdBodyweightSave {
            bodyweightSaveStarted = true
            await withCheckedContinuation { continuation in
                bodyweightSaveRelease = continuation
            }
        }
        if let bodyweightSaveError { throw bodyweightSaveError }
        savedBodyweightEntries.removeAll { $0.id == entry.id }
        savedBodyweightEntries.append(entry)
        if var remoteBodyweightEntries {
            remoteBodyweightEntries.removeAll { $0.id == entry.id }
            remoteBodyweightEntries.append(entry)
            self.remoteBodyweightEntries = remoteBodyweightEntries
        }
        if let latest = (remoteBodyweightEntries ?? savedBodyweightEntries)
            .filter({ ($0.actual ?? 0) > 0 })
            .max(by: { $0.targetDate < $1.targetDate }),
           let actual = latest.actual {
            profile.bodyweightPounds = actual
        }
    }
    func deleteBodyweightEntry(id: UUID, ownerID: UUID) async throws {
        if let bodyweightDeleteError { throw bodyweightDeleteError }
        deletedBodyweightIDs.append(id)
        savedBodyweightEntries.removeAll { $0.id == id }
        remoteBodyweightEntries?.removeAll { $0.id == id }
        profile.bodyweightPounds = (remoteBodyweightEntries ?? savedBodyweightEntries)
            .filter { ($0.actual ?? 0) > 0 }
            .max(by: { $0.targetDate < $1.targetDate })?.actual ?? 0
    }
    func strengthGoalTargets() async throws -> [String: Double]? { nil }
    func saveStrengthGoalTargets(_ targets: [String: Double]) async throws {}
    func saveTrainingGoals(_ goalIDs: [String]) async throws {}
    func releaseBodyweightSave() {
        bodyweightSaveRelease?.resume()
        bodyweightSaveRelease = nil
    }
}


final class InMemorySupabaseAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { lock.withLock { values[key] = nil } }
}

private actor ProofFinalizationRequestCapture {
    private(set) var requests: [URLRequest] = []
    private let ownerID: UUID
    private let liftID: UUID

    init(ownerID: UUID, liftID: UUID) {
        self.ownerID = ownerID
        self.liftID = liftID
    }

    func upload(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let body = try JSONSerialization.data(withJSONObject: ["Id": "fixture-object", "Key": url.path])
        return (body, response)
    }

    func finalize(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        // An acknowledgement can be lost even if the server attached this asset.
        if requests.count == 2 { throw URLError(.timedOut) }

        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.lastPathComponent, "complete_lift_media_upload_if_current")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertTrue(body["expected_asset_id"] is NSNull)
        XCTAssertEqual((body["target_lift_id"] as? String).flatMap(UUID.init(uuidString:)), liftID)
        let assetID = try XCTUnwrap(body["target_asset_id"] as? String)
        let path = try XCTUnwrap(body["uploaded_storage_path"] as? String)
        let contentType = try XCTUnwrap(body["uploaded_content_type"] as? String)
        let size = try XCTUnwrap(body["uploaded_byte_count"] as? Int)
        XCTAssertTrue(path.hasSuffix("/\(assetID.lowercased()).mp4"))
        let receipt: [String: Any] = [
            "id": assetID, "owner_id": ownerID.uuidString, "storage_path": path, "content_type": contentType,
            "byte_count": size, "created_at": "2026-12-01T12:00:00Z"
        ]
        return (try JSONSerialization.data(withJSONObject: receipt),
                try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
}

private actor WorkoutSyncRequestCapture {
    private(set) var requests: [URLRequest] = []
    private var markerPages = 0

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil
        ))
        if request.url?.lastPathComponent == "delete_own_workout_plan" {
            return (Data("true".utf8), response)
        }
        if request.url?.lastPathComponent == "workout_plan_deletions" {
            markerPages += 1
            let rows = markerPages == 1 ? (0..<200).map { _ in ["id": UUID().uuidString] } : []
            return (try JSONSerialization.data(withJSONObject: rows), response)
        }
        return (Data(), response)
    }
}

private actor WaistMeasurementRequestCapture {
    enum Reply: Sendable {
        case rows([WaistMeasurement])
        case timeout
        case duplicate
        case denied
    }

    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(replies: [Reply]) { self.replies = replies }

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw LiftRankServiceError.configurationMissing }
        let data: Data
        let status: Int
        switch replies.removeFirst() {
        case .rows(let rows):
            data = try JSONSerialization.data(withJSONObject: rows.map { row -> [String: Any] in
                ["id": row.id.uuidString, "owner_id": row.ownerID.uuidString,
                 "measured_on": row.measuredOn, "waist_cm": NSDecimalNumber(decimal: row.centimeters)]
            })
            status = 200
        case .timeout:
            throw URLError(.timedOut)
        case .duplicate:
            data = Data(#"{"code":"23505","message":"Duplicate fixture date"}"#.utf8)
            status = 409
        case .denied:
            data = Data(#"{"code":"42501","message":"Permission denied"}"#.utf8)
            status = 403
        }
        return (data, try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                   httpVersion: nil, headerFields: nil)))
    }
}

private actor BodyweightRequestCapture {
    private(set) var requests: [URLRequest] = []
    private let ownerID: UUID
    private let entryID: UUID
    private var notes = "Before edit"
    private var patchErrorCode: String?

    init(ownerID: UUID, entryID: UUID) {
        self.ownerID = ownerID
        self.entryID = entryID
    }

    func failNextPatch(with code: String) { patchErrorCode = code }

    func fetch(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        var data = Data()
        var status = 200
        switch url.lastPathComponent {
        case "bodyweight_records":
            data = try JSONSerialization.data(withJSONObject: [[
                "id": entryID.uuidString, "user_id": ownerID.uuidString, "weight": 190,
                "recorded_at": "2026-10-10T12:13:14.123456+00:00", "notes": notes
            ]])
        case "profile_private_details":
            data = Data("{\"bodyweight_lb\":190}".utf8)
        case "patch_own_bodyweight_checkin":
            if let patchErrorCode {
                self.patchErrorCode = nil
                status = 409
                data = try JSONSerialization.data(withJSONObject: ["code": patchErrorCode, "message": "Fixture conflict"])
            } else if let body = request.httpBody,
                      let parameters = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let changes = parameters["changes"] as? [String: String], let changedNotes = changes["notes"] {
                notes = changedNotes
            }
        case "save_bodyweight_checkin": break
        default: throw LiftRankServiceError.configurationMissing
        }
        return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}

@MainActor
private final class PlaybackSigningService: MediaUploadService {
    private(set) var viewers: [UUID] = []
    var denied = false


    func signedPlaybackURL(assetID: UUID, viewerID: UUID) async throws -> URL {
        viewers.append(viewerID)
        if denied { throw LiftRankServiceError.permissionDenied }
        return try XCTUnwrap(URL(string: "https://example.test/asset/\(viewers.count)"))
    }
}

final class FollowingFeedProjectionTests: XCTestCase {
    private let viewerID = UUID(uuidString: "a0000000-0000-0000-0000-000000000001")!
    private let athleteID = "a0000000-0000-0000-0000-000000000002"

    func testFollowingPreservesAuthorizedAudiencesAndDestinations() throws {
        var discussion = liftEvent(index: 3)
        let discussionID = sourceID(3)
        discussion["source"] = "forum_post"
        discussion["id"] = "discussion:\(discussionID)"
        discussion["kind"] = "discussion_posted"
        discussion["audience"] = "community"
        discussion["reasons"] = ["joined_community"]
        discussion["community_id"] = sourceID(20)
        discussion["proof_status"] = NSNull()
        discussion["destination"] = ["kind": "discussion", "id": discussionID]
        var workout = liftEvent(index: 1)
        workout["source"] = "workout_share"
        workout["id"] = "workout-share:\(sourceID(1))"
        workout["kind"] = "workout_shared"
        workout["audience"] = "gym"
        workout["proof_status"] = NSNull()
        workout["destination"] = ["kind": "athlete", "id": athleteID]

        let page = try decode([discussion, liftEvent(index: 2), workout]).page(viewerID: viewerID, previous: nil)
        XCTAssertEqual(page.items.map(\.audience), [.community, .public, .gym])
        XCTAssertEqual(page.items.map(\.destination),
                       [.discussion(UUID(uuidString: discussionID)!), .lift(UUID(uuidString: sourceID(2))!),
                        .athlete(UUID(uuidString: athleteID)!)])
        XCTAssertEqual(page.items[1].proof, .videoBacked)

        var friendLift = liftEvent(index: 2)
        friendLift["audience"] = "friends"
        XCTAssertThrowsError(try decode([friendLift]).page(viewerID: viewerID, previous: nil))
        friendLift["destination"] = ["kind": "athlete", "id": athleteID]
        XCTAssertNoThrow(try decode([friendLift]).page(viewerID: viewerID, previous: nil))
        friendLift["destination"] = ["kind": "athlete", "id": viewerID.uuidString.lowercased()]
        XCTAssertThrowsError(try decode([friendLift]).page(viewerID: viewerID, previous: nil))
    }

    func testFollowingChecksMicrosecondsAndRequiresTheSameCursorEpoch() throws {
        let rows = (1...25).reversed().map { liftEvent(index: $0) }
        let cursor = FollowingFeedCursor(scope: String(repeating: "a", count: 32), asOf: "2026-12-12T21:00:00Z",
                                         occurredAt: timestamp(1), id: "lift:\(sourceID(1))")
        let first = try decode(rows, next: cursor).page(viewerID: viewerID, previous: nil)
        XCTAssertEqual(first.items.count, 25)
        XCTAssertEqual(first.nextCursor, cursor)
        let continuation = try decode([liftEvent(index: 0)]).page(viewerID: viewerID, previous: cursor)
        XCTAssertEqual(continuation.items.count, 1)
        XCTAssertThrowsError(try decode([liftEvent(index: 2)]).page(viewerID: viewerID, previous: cursor))
        XCTAssertThrowsError(try decode(rows.reversed(), next: cursor).page(viewerID: viewerID, previous: nil))
        XCTAssertThrowsError(try decode([], restart: true).page(viewerID: viewerID, previous: nil))
        XCTAssertTrue(try decode([], restart: true).page(viewerID: viewerID, previous: cursor).restartRequired)

        let older = FollowingFeedCursor(scope: String(repeating: "b", count: 32), asOf: cursor.asOf,
                                        occurredAt: timestamp(26), id: "lift:\(sourceID(26))")
        XCTAssertThrowsError(try decode(rows, next: cursor).page(viewerID: viewerID, previous: older))
    }

    private func sourceID(_ index: Int) -> String {
        "10000000-0000-0000-0000-\(String(format: "%012d", index))"
    }

    private func timestamp(_ index: Int) -> String {
        "2026-12-12T20:59:59.\(String(format: "%06d", index))Z"
    }

    private func liftEvent(index: Int) -> [String: Any] {
        let id = sourceID(index)
        return ["id": "lift:\(id)", "source": "lift_submission", "source_id": id, "actor_id": athleteID,
                "actor_name": "Taylor", "kind": "top_lift", "occurred_at": timestamp(index),
                "audience": "public", "reasons": ["friend"], "community_id": NSNull(), "title": "Top lift",
                "destination": ["kind": "lift", "id": id], "proof_status": "video_backed", "suppression": "eligible"]
    }

    private func decode(_ items: [[String: Any]], next: FollowingFeedCursor? = nil,
                        restart: Bool = false) throws -> FollowingFeedResponseDTO {
        let cursor: Any
        if let next {
            cursor = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next))
        } else {
            cursor = NSNull()
        }
        let json = try JSONSerialization.data(withJSONObject: ["items": items, "next_cursor": cursor, "restart_required": restart])
        return try JSONDecoder().decode(FollowingFeedResponseDTO.self, from: json)
    }
}
