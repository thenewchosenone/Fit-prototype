import Foundation
import UIKit

@MainActor
extension AppState {
    func saveBodyweight(_ entry: BodyweightEntry, original: BodyweightEntry?, ownerID: UUID) async throws {
        guard currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        guard let actual = entry.actual, actual.isFinite, actual > 0 else {
            throw LiftRankServiceError.invalidInput("Enter a valid measurement.")
        }
        Haptics.light()
        guard isAuthenticated, !isDemoMode else {
            trainingProgressStore.updateBodyweight(entry)
            setLocalBodyweight(fromHistoryUsing: currentProfile.bodyweightPounds)
            return
        }
        guard accountSession?.userID == ownerID else { throw LiftRankServiceError.sessionExpired }
        do {
            try await profileStore.saveBodyweightEntry(entry, original: original, ownerID: ownerID)
        } catch let error as BodyweightCheckInConflict {
            await synchronizeAuthenticatedBodyweightEntries(for: ownerID)
            throw error
        }
        guard accountSession?.userID == ownerID, currentProfile.id == ownerID else { return }
        bodyweightHistoryRequestID = nil
        pendingBodyweightRefreshOwnerID = ownerID
        await retryPendingBodyweightRefresh(for: ownerID)
    }

    func deleteBodyweight(_ entry: BodyweightEntry, ownerID: UUID) async throws {
        guard currentProfile.id == ownerID else { throw LiftRankServiceError.sessionExpired }
        Haptics.warning()
        guard isAuthenticated, !isDemoMode else {
            trainingProgressStore.deleteBodyweight(id: entry.id)
            setLocalBodyweight(fromHistoryUsing: 0)
            return
        }
        guard accountSession?.userID == ownerID else { throw LiftRankServiceError.sessionExpired }
        do {
            try await profileStore.deleteBodyweightEntry(id: entry.id, ownerID: ownerID)
        } catch let error as BodyweightCheckInConflict {
            await synchronizeAuthenticatedBodyweightEntries(for: ownerID)
            throw error
        }
        guard accountSession?.userID == ownerID, currentProfile.id == ownerID else { return }
        bodyweightHistoryRequestID = nil
        pendingBodyweightRefreshOwnerID = ownerID
        trainingProgressStore.deleteBodyweight(id: entry.id)
        repository.persistWorkoutSnapshotWithoutBlockingUI()
        await retryPendingBodyweightRefresh(for: ownerID)
    }

    private func setLocalBodyweight(fromHistoryUsing fallback: Double) {
        var profile = currentProfile
        profile.bodyweightPounds = ProfileDataAuthority.latestLoggedBodyweight(
            profilePounds: fallback, entries: repository.bodyweightEntries
        )
        profileStore.saveProfile(profile)
        repository.persistWorkoutSnapshotWithoutBlockingUI()
    }

    @discardableResult
    func saveProfilePhoto(_ image: UIImage) async -> Bool {
        do {
            profilePhotoMutation += 1
            let mutation = profilePhotoMutation
            var profile = currentProfile
            let userID = profile.id
            let mode: AccountMode = isDemoMode ? .demo : .authenticated
            profile.avatarPath = try await profilePhotoStore.save(image: image, userID: profile.id, mode: mode)
            profileStore.saveProfile(profile)
            repository.persistWorkoutSnapshotWithoutBlockingUI()
            guard isAuthenticated, !isDemoMode else {
                Haptics.success()
                return true
            }
            guard let avatarPath = profile.avatarPath,
                  let fileURLs = profilePhotoStore.fileURLs(for: avatarPath) else {
                accountMessage = "Lift Rivals couldn't prepare that profile photo for upload."
                Haptics.warning()
                return false
            }
            Task {
                do {
                    guard repository.currentProfile.id == userID,
                          mutation == profilePhotoMutation else { return }
                    let uploadedAvatarPath = try await profileStore.uploadProfileAvatar(
                        avatarPath: avatarPath,
                        fullImageURL: fileURLs.fullImageURL,
                        thumbnailURL: fileURLs.thumbnailURL
                    )
                    guard repository.currentProfile.id == userID,
                          mutation == profilePhotoMutation else { return }
                    if uploadedAvatarPath != avatarPath {
                        let (fullImageData, thumbnailData) = try await Task.detached(priority: .utility) {
                            try (
                                Data(contentsOf: fileURLs.fullImageURL),
                                Data(contentsOf: fileURLs.thumbnailURL)
                            )
                        }.value
                        try await profilePhotoStore.cache(
                            fullImageData: fullImageData,
                            thumbnailData: thumbnailData,
                            avatarPath: uploadedAvatarPath
                        )
                    }
                    guard repository.currentProfile.id == userID,
                          mutation == profilePhotoMutation else { return }
                    profile.avatarPath = uploadedAvatarPath
                    _ = try await profileStore.updateProfile(profile)
                    profilePhotoStore.markUploadComplete(avatarPath: avatarPath)
                    profilePhotoStore.markUploadComplete(avatarPath: uploadedAvatarPath)
                    if uploadedAvatarPath != avatarPath {
                        profilePhotoStore.remove(avatarPath: avatarPath)
                    }
                    repository.persistWorkoutSnapshotWithoutBlockingUI()
                } catch {
                    accountMessage = userMessage(error)
                }
            }
            Haptics.success()
            return true
        } catch {
            accountMessage = "Lift Rivals couldn't save that profile photo."
            return false
        }
    }

    func removeProfilePhoto() {
        profilePhotoMutation += 1
        let mutation = profilePhotoMutation
        let oldPath = currentProfile.avatarPath
        var profile = currentProfile
        let userID = profile.id
        profile.avatarPath = nil
        profileStore.saveProfile(profile)
        profilePhotoStore.remove(avatarPath: oldPath)
        repository.persistWorkoutSnapshotWithoutBlockingUI()
        guard isAuthenticated, !isDemoMode else {
            Haptics.warning()
            return
        }
        Task {
            do {
                guard repository.currentProfile.id == userID,
                      mutation == profilePhotoMutation else { return }
                try await profileStore.removeProfileAvatar(avatarPath: oldPath)
                guard repository.currentProfile.id == userID,
                      mutation == profilePhotoMutation else { return }
                _ = try await profileStore.updateProfile(profile)
                repository.persistWorkoutSnapshotWithoutBlockingUI()
            } catch {
                accountMessage = userMessage(error)
            }
        }
        Haptics.warning()
    }

    func cacheAuthenticatedProfilePhotoIfNeeded() async {
        guard isAuthenticated, !isDemoMode,
              let avatarPath = currentProfile.avatarPath else { return }
        guard !(await profilePhotoStore.hasThumbnailWithoutBlockingUI(for: avatarPath)) else { return }
        let userID = currentProfile.id
        do {
            guard let download = try await profileStore.downloadProfileAvatar(avatarPath: avatarPath) else { return }
            guard repository.currentProfile.id == userID,
                  repository.currentProfile.avatarPath == avatarPath else { return }
            try await profilePhotoStore.cache(
                fullImageData: download.fullImageData,
                thumbnailData: download.thumbnailData,
                avatarPath: avatarPath
            )
            profilePhotoStore.markUploadComplete(avatarPath: avatarPath)
            objectWillChange.send()
            repository.persistWorkoutSnapshotWithoutBlockingUI()
        } catch {
            accountMessage = userMessage(error)
        }
    }

    func uploadProfilePhotoIfNeeded(avatarPath: String?) async throws -> String? {
        guard !isDemoMode,
              let userID = accountSession?.userID,
              userID == currentProfile.id,
              let avatarPath else { return avatarPath }
        guard let fileURLs = profilePhotoStore.fileURLs(for: avatarPath) else { return avatarPath }
        guard repository.currentProfile.id == userID else { throw LiftRankServiceError.sessionExpired }
        let uploadedAvatarPath = try await profileStore.uploadProfileAvatar(
            avatarPath: avatarPath,
            fullImageURL: fileURLs.fullImageURL,
            thumbnailURL: fileURLs.thumbnailURL
        )
        guard repository.currentProfile.id == userID else { throw LiftRankServiceError.sessionExpired }
        if uploadedAvatarPath != avatarPath {
            let (fullImageData, thumbnailData) = try await Task.detached(priority: .utility) {
                try (
                    Data(contentsOf: fileURLs.fullImageURL),
                    Data(contentsOf: fileURLs.thumbnailURL)
                )
            }.value
            try await profilePhotoStore.cache(
                fullImageData: fullImageData,
                thumbnailData: thumbnailData,
                avatarPath: uploadedAvatarPath
            )
        }
        guard repository.currentProfile.id == userID else { throw LiftRankServiceError.sessionExpired }
        profilePhotoStore.markUploadComplete(avatarPath: avatarPath)
        profilePhotoStore.markUploadComplete(avatarPath: uploadedAvatarPath)
        if uploadedAvatarPath != avatarPath {
            profilePhotoStore.remove(avatarPath: avatarPath)
        }
        return uploadedAvatarPath
    }

}
