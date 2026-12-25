import Combine
import Foundation

@MainActor
final class ProfileStore: ObservableObject {
    private let repository: any ProfileRepository
    private var profileService: (any ProfileService)?
    private var cancellable: AnyCancellable?
    private var profileCardRequests: [UUID: UUID] = [:]

    init(
        repository: any ProfileRepository,
        profileService: (any ProfileService)? = nil
    ) {
        self.repository = repository
        self.profileService = profileService
        cancellable = repository.profileChanges.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func updateService(_ profileService: any ProfileService) {
        invalidateVisitorCardRequests()
        self.profileService = profileService
    }

    func invalidateVisitorCardRequests() {
        profileCardRequests.removeAll()
    }

    func fetchAuthenticatedProfile() async throws -> AuthenticatedProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.authenticatedProfile()
    }

    func sharedWorkoutStats(userID: UUID) async throws -> SharedWorkoutStats? {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.sharedWorkoutStats(userID: userID)
    }

    func recordFriendWorkoutStart(workoutID: UUID, ownerID: UUID) async throws {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.recordFriendWorkoutStart(workoutID: workoutID, ownerID: ownerID)
    }

    func recordFriendTopLift(liftID: UUID) async throws {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.recordFriendTopLift(liftID: liftID)
    }

    func friendTrainingActivity() async throws -> [FriendTrainingActivity] {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.friendTrainingActivity()
    }

    func hasPublicProfileLink(userID: UUID) async throws -> Bool {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let viewerID = repository.currentProfile.id
        let allowed = try await profileService.hasPublicProfileLink(userID: userID, viewerID: viewerID)
        return allowed && repository.currentProfile.id == viewerID && !Task.isCancelled
    }

    func publicProfile(userID: UUID) async throws -> UserProfile? {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let viewerID = repository.currentProfile.id
        let requestID = UUID()
        profileCardRequests[userID] = requestID
        defer {
            if profileCardRequests[userID] == requestID { profileCardRequests[userID] = nil }
        }

        do {
            let card = try await profileService.profileCard(userID: userID, viewerID: viewerID)
            guard repository.currentProfile.id == viewerID, profileCardRequests[userID] == requestID else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            guard card.id == userID else { throw LiftRankServiceError.permissionDenied }
            return mergePublicProfileCard(card)
        } catch {
            if repository.currentProfile.id == viewerID, profileCardRequests[userID] == requestID,
               userID != viewerID, !Task.isCancelled, !(error is CancellationError) {
                // A failed revalidation cannot authorize use of fields from the old card.
                if let index = repository.profiles.firstIndex(where: { $0.id == userID }) {
                    repository.profiles[index] = repository.profiles[index].redactingVisitorFields
                }
            }
            throw error
        }
    }

    func saveSettings(_ settings: ProfileSettingsSnapshot, expected: ProfileSettingsSnapshot) async throws -> AuthenticatedProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let userID = repository.currentProfile.id
        let remote = try await profileService.saveSettings(settings, expected: expected)
        guard repository.currentProfile.id == userID, remote.id == userID else {
            throw LiftRankServiceError.sessionExpired
        }
        applyAuthenticatedProfile(remote, retainingDemoProfiles: false)
        return remote
    }

    func saveAuthenticatedProfile(
        _ draft: ProfileDraft,
        retainingDemoProfiles: Bool
    ) async throws -> AuthenticatedProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let expectedUserID = repository.currentProfile.id
        let remote = try await profileService.saveProfile(draft)
        guard repository.currentProfile.id == expectedUserID,
              remote.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        applyAuthenticatedProfile(remote, retainingDemoProfiles: retainingDemoProfiles)
        return remote
    }

    func changeAuthenticatedUsername(
        _ username: String,
        retainingDemoProfiles: Bool
    ) async throws -> AuthenticatedProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let expectedUserID = repository.currentProfile.id
        let existing = try await profileService.authenticatedProfile()
        guard existing.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        _ = try await profileService.changeUsername(
            currentUsername: existing.username,
            newUsername: username
        )
        let remote = try await profileService.authenticatedProfile()
        guard repository.currentProfile.id == expectedUserID,
              remote.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        applyAuthenticatedProfile(remote, retainingDemoProfiles: retainingDemoProfiles)
        return remote
    }

    var currentProfile: UserProfile { repository.currentProfile }
    var profiles: [UserProfile] { repository.profiles }
    var gyms: [Gym] { repository.gyms }
    var joinedGymIDs: Set<UUID> { repository.joinedGymIDs }
    var joinedGyms: [Gym] { gyms.filter { joinedGymIDs.contains($0.id) } }
    var joinedGymCount: Int { joinedGymIDs.count }

    func canJoinAnotherGym(maximumMemberships: Int) -> Bool {
        joinedGymCount < maximumMemberships
    }

    func isGymJoined(_ gymID: UUID) -> Bool {
        joinedGymIDs.contains(gymID)
    }

    func isPrimaryGym(_ gymID: UUID) -> Bool {
        currentProfile.primaryGymID == gymID
    }

    func profile(id: UUID) -> UserProfile? {
        profiles.first { $0.id == id }
    }

    func saveProfile(_ profile: UserProfile, insertIfMissing: Bool = true) {
        if repository.currentProfile != profile {
            repository.currentProfile = profile
        }
        if let index = repository.profiles.firstIndex(where: { $0.id == profile.id }) {
            if repository.profiles[index] != profile {
                repository.profiles[index] = profile
            }
        } else if insertIfMissing {
            repository.profiles.insert(profile, at: 0)
        }
    }

    func updateProfile(_ profile: UserProfile) async throws -> UserProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let expectedUserID = repository.currentProfile.id
        guard profile.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        var saved = try await profileService.updateProfile(profile)
        guard repository.currentProfile.id == expectedUserID,
              saved.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        saved.avatarPath = profile.avatarPath
        saveProfile(saved)
        return saved
    }

    func saveEditedProfile(
        _ profile: UserProfile,
        primaryGym: Gym?,
        privacy: ProfilePrivacySettings,
        authenticated: Bool,
        allowUsernameChange: Bool = false,
        updatePrimaryGym: Bool = false
    ) async throws -> UserProfile {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let expectedUserID = repository.currentProfile.id
        guard profile.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        var saved: UserProfile
        var profileToSave = profile
        if authenticated {
            let existing = try await profileService.authenticatedProfile()
            guard repository.currentProfile.id == expectedUserID,
                  existing.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
            if allowUsernameChange {
                _ = try await profileService.changeUsername(
                    currentUsername: existing.username,
                    newUsername: profile.username
                )
            } else {
                profileToSave.username = existing.username
            }
            let remote = try await profileService.saveProfile(ProfileDraft(
                username: profileToSave.username,
                displayName: profile.displayName,
                bio: profile.bio ?? existing.bio,
                avatarPath: profile.avatarPath,
                preferredUnit: profile.preferredUnit,
                birthDate: existing.birthDate,
                sexCategory: profile.sexCategory,
                heightCentimeters: profile.heightInches * 2.54,
                bodyweightPounds: profile.bodyweightPounds,
                cityID: profile.cityID,
                city: profile.city,
                region: profile.state,
                countryCode: profile.countryCode ?? existing.countryCode ?? "US",
                yearsExperience: profile.yearsExperience,
                experienceLevel: profile.experienceLevel,
                privacy: privacy,
                completesOnboarding: existing.onboardingCompleted,
                trainingFocus: profile.trainingFocus,
                updatesPrimaryGym: updatePrimaryGym || primaryGym != nil,
                primaryGymID: primaryGym?.id
            ))
            guard repository.currentProfile.id == expectedUserID,
                  remote.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
            applyAuthenticatedProfile(remote, retainingDemoProfiles: false)
            saved = currentProfile
        } else {
            if allowUsernameChange {
                _ = try await profileService.changeUsername(
                    currentUsername: repository.currentProfile.username,
                    newUsername: profile.username
                )
            } else {
                profileToSave.username = repository.currentProfile.username
            }
            saved = try await profileService.updateProfile(profileToSave)
            guard repository.currentProfile.id == expectedUserID,
                  saved.id == expectedUserID else { throw LiftRankServiceError.sessionExpired }
        }

        if let primaryGym {
            saved.primaryGymID = primaryGym.id
            saved.primaryGymName = primaryGym.name
        } else if updatePrimaryGym {
            saved.primaryGymID = UUID()
            saved.primaryGymName = ""
        }
        saveProfile(saved)
        return saved
    }

    func uploadProfileAvatar(avatarPath: String, fullImageURL: URL, thumbnailURL: URL) async throws -> String {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.uploadProfileAvatar(
            avatarPath: avatarPath,
            fullImageURL: fullImageURL,
            thumbnailURL: thumbnailURL
        )
    }

    func downloadProfileAvatar(avatarPath: String) async throws -> ProfileAvatarDownload? {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.downloadProfileAvatar(avatarPath: avatarPath)
    }

    func removeProfileAvatar(avatarPath: String?) async throws {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.removeProfileAvatar(avatarPath: avatarPath)
    }

    func fetchBodyweightHistory(ownerID: UUID) async throws -> BodyweightHistorySnapshot {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        return try await profileService.fetchBodyweightHistory(ownerID: ownerID)
    }

    func saveBodyweightEntry(_ entry: BodyweightEntry, original: BodyweightEntry?, ownerID: UUID) async throws {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.saveBodyweightEntry(entry, original: original, ownerID: ownerID)
    }

    func deleteBodyweightEntry(id: UUID, ownerID: UUID) async throws {
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.deleteBodyweightEntry(id: id, ownerID: ownerID)
    }

    func waistMeasurements(ownerID: UUID) async throws -> [WaistMeasurement] {
        guard repository.currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        let measurements = try await profileService.waistMeasurements(ownerID: ownerID)
        guard repository.currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        return measurements
    }

    func saveWaistMeasurement(_ measurement: WaistMeasurement, original: WaistMeasurement?, ownerID: UUID) async throws {
        guard repository.currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.saveWaistMeasurement(measurement, original: original, ownerID: ownerID)
    }

    func deleteWaistMeasurement(_ original: WaistMeasurement, ownerID: UUID) async throws {
        guard repository.currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        guard let profileService else { throw LiftRankServiceError.configurationMissing }
        try await profileService.deleteWaistMeasurement(original, ownerID: ownerID)
    }

    func applyAuthenticatedProfile(_ remote: AuthenticatedProfile, retainingDemoProfiles: Bool) {
        let isSameAccount = repository.currentProfile.id == remote.id
        var local = repository.currentProfile
        local.id = remote.id
        local.username = remote.username
        local.displayName = remote.displayName
        local.bio = remote.bio
        local.preferredUnit = remote.preferredUnit
        local.trainingFocus = remote.trainingFocus
        local.sexCategory = remote.sexCategory ?? .male
        local.divisionUnavailable = remote.sexCategory == nil
        local.heightInches = (remote.heightCentimeters ?? 0) / 2.54
        local.bodyweightPounds = remote.bodyweightPounds ?? 0
        local.city = remote.city ?? ""
        local.state = remote.region ?? ""
        local.countryCode = remote.countryCode
        local.cityID = remote.cityID
        local.yearsExperience = remote.yearsExperience ?? 0
        local.experienceLevel = remote.experienceLevel ?? .beginner
        local.hideExactAge = remote.privacy.ageBandAudience == .privateProfile
        local.hideBodyweight = remote.privacy.bodyweightAudience == .privateProfile
        local.hideCity = remote.privacy.locationAudience == .privateProfile
        local.hideGym = remote.privacy.gymAudience == .privateProfile
        local.hideLiftVideos = !remote.privacy.showLiftVideos
        local.profileAudience = remote.privacy.profileAudience
        local.avatarPath = remote.avatarPath

        if repository.currentProfile != local {
            repository.currentProfile = local
        }
        if !retainingDemoProfiles && !isSameAccount {
            if repository.profiles != [local] {
                repository.profiles = [local]
            }
        } else if let index = repository.profiles.firstIndex(where: { $0.id == local.id }) {
            if repository.profiles[index] != local {
                repository.profiles[index] = local
            }
        } else {
            repository.profiles.insert(local, at: 0)
        }
    }

    func replaceGymDirectory(_ gyms: [Gym], memberships: [GymMembershipRecord]) {
        if repository.gyms != gyms {
            repository.gyms = gyms
        }
        let joinedGymIDs = Set(memberships.filter { $0.leftAt == nil }.map(\.gymID))
        if repository.joinedGymIDs != joinedGymIDs {
            repository.joinedGymIDs = joinedGymIDs
        }
        guard let primaryMembership = memberships.first(where: { $0.isPrimary && $0.leftAt == nil }),
              let primaryGym = gyms.first(where: { $0.id == primaryMembership.gymID }) else {
            clearPrimaryGym()
            return
        }
        setPrimaryGym(primaryGym)
    }

    func clearGymDirectory() {
        repository.gyms = []
        repository.joinedGymIDs = []
        clearPrimaryGym()
    }

    private func clearPrimaryGym() {
        var profile = repository.currentProfile
        profile.primaryGymID = UUID()
        profile.primaryGymName = ""
        saveProfile(profile, insertIfMissing: false)
    }

    @discardableResult
    func mergePublicProfileCard(_ card: PublicProfileCard) -> UserProfile {
        var profile = MockData.emptyProfile
        profile.id = card.id
        profile.username = card.username
        profile.displayName = card.displayName
        profile.bio = card.bio
        profile.avatarPath = card.avatarPath
        profile.countryCode = card.countryCode
        profile.ageGroup = card.ageBand ?? "Hidden"
        profile.sexCategory = card.sexCategory ?? .male
        profile.divisionUnavailable = card.sexCategory == nil
        profile.city = card.city ?? ""
        profile.state = card.region ?? ""
        profile.primaryGymID = card.primaryGymID ?? UUID()
        profile.primaryGymName = card.primaryGymName ?? "Hidden"
        profile.bodyweightPounds = card.bodyweightPounds ?? 0
        profile.bodyweightLastUpdatedAt = card.bodyweightLastUpdatedAt
        profile.hideExactAge = card.ageBand == nil
        profile.hideBodyweight = card.bodyweightPounds == nil
        profile.hideCity = card.city == nil
        profile.hideGym = card.primaryGymID == nil

        if let index = repository.profiles.firstIndex(where: { $0.id == profile.id }) {
            repository.profiles[index] = profile
        } else {
            repository.profiles.append(profile)
        }
        return profile
    }

    @discardableResult
    func joinGym(_ gym: Gym, maximumMemberships: Int) -> Bool {
        repository.joinGym(gym, maximumMemberships: maximumMemberships)
    }

    func leaveGym(_ gym: Gym) {
        repository.leaveGym(gym)
    }

    func setPrimaryGym(_ gym: Gym) {
        var profile = repository.currentProfile
        profile.primaryGymID = gym.id
        profile.primaryGymName = gym.name
        repository.currentProfile = profile
    }
}


extension UserProfile {
    var redactingVisitorFields: UserProfile {
        var profile = self
        profile.city = ""
        profile.state = ""
        profile.cityID = nil
        profile.countryCode = nil
        profile.primaryGymID = MockData.emptyProfile.primaryGymID
        profile.primaryGymName = ""
        profile.bodyweightPounds = 0
        profile.bodyweightLastUpdatedAt = nil
        profile.ageGroup = "Hidden"
        profile.hideCity = true
        profile.hideGym = true
        profile.hideBodyweight = true
        profile.hideExactAge = true
        profile.hideLiftVideos = true
        return profile
    }
}
