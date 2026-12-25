import Combine
import Foundation
import UserNotifications

@MainActor
final class NotificationStore: ObservableObject {
    @Published private(set) var hasLoaded = false
    var refreshError: String? { loadError }
    private let repository: any NotificationRepository
    private let deviceID: String
    private var notificationService: (any NotificationService)?
    private var cancellable: AnyCancellable?
    private var cachedUserID: UUID
    private var cachedUnreadCountRevision: Int?
    private var cachedUnreadCount: Int?
    private var cachedSortedNotificationsRevision: Int?
    private var cachedSortedNotifications: [NotificationItem]?
    private var presentationGeneration = UUID()
    private var refreshRequestID: UUID?
    @Published private var isPresentationSuspended = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var isMarkingRead = false
    @Published private(set) var loadError: String?
    @Published private(set) var markReadError: String?

    init(
        repository: any NotificationRepository,
        notificationService: (any NotificationService)? = nil,
        deviceID: String? = nil
    ) {
        self.repository = repository
        self.notificationService = notificationService
        self.deviceID = deviceID ?? Self.persistedDeviceID()
        self.cachedUserID = repository.currentProfile.id
        cancellable = repository.notificationChanges.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func updateService(_ notificationService: any NotificationService) {
        self.notificationService = notificationService
        clearPresentation()
    }

    func refreshProductionData() async {
        resetAccountScopedCacheIfNeeded()
        guard !isPresentationSuspended, let notificationService else { return }
        let ownerID = cachedUserID
        let generation = presentationGeneration
        let requestID = UUID()
        refreshRequestID = requestID
        isRefreshing = true
        defer {
            if refreshRequestID == requestID {
                refreshRequestID = nil
                hasLoaded = true
                isRefreshing = false
            }
        }
        do {
            let notifications = try await notificationService.notifications(ownerID: ownerID)
            guard isCurrent(ownerID: ownerID, generation: generation), refreshRequestID == requestID else { return }
            loadError = nil
            replaceNotifications(notifications)
        } catch {
            guard isCurrent(ownerID: ownerID, generation: generation), refreshRequestID == requestID else { return }
            loadError = "Couldn’t refresh notifications."
        }
    }

    static func pushEnvironment(signingEnvironment: String?) -> String? {
        switch signingEnvironment {
        case "development": "sandbox"
        case "production": "production"
        default: nil
        }
    }

    func registerPushToken(_ token: String, userID: UUID, environment: String) async throws {
        guard !token.isEmpty, repository.currentProfile.id == userID, let notificationService else { return }
        let registration = PushDeviceRegistration(
            id: UUID(),
            userID: userID,
            deviceID: deviceID,
            token: token,
            environment: environment,
            updatedAt: .now
        )
        try await notificationService.registerDevice(registration)
    }

    func revokeCurrentDevice() async {
        guard let notificationService else { return }
        let ownerID = repository.currentProfile.id
        try? await notificationService.revokeDevice(deviceID: deviceID, ownerID: ownerID)
    }

    var readyGeneration: UUID? {
        guard !isPresentationSuspended, cachedUserID == repository.currentProfile.id else { return nil }
        return presentationGeneration
    }

    func currentNotification(id: UUID, generation: UUID?) -> NotificationItem? {
        guard let generation, readyGeneration == generation else { return nil }
        return repository.notifications.first { $0.id == id }
    }

    var notifications: [NotificationItem] {
        guard readyGeneration != nil else { return [] }
        return repository.notifications
    }
    var sortedNotifications: [NotificationItem] {
        guard readyGeneration != nil else { return [] }
        let revision = repository.notificationsRevision
        if let cachedSortedNotifications, cachedSortedNotificationsRevision == revision {
            return cachedSortedNotifications
        }
        let sorted = repository.notifications.sorted { $0.createdAt > $1.createdAt }
        cachedSortedNotifications = sorted
        cachedSortedNotificationsRevision = revision
        return sorted
    }
    var unreadCount: Int {
        guard readyGeneration != nil else { return 0 }
        let revision = repository.notificationsRevision
        if let cachedUnreadCount, cachedUnreadCountRevision == revision {
            return cachedUnreadCount
        }
        let count = repository.notifications.lazy.filter { !$0.isRead }.count
        cachedUnreadCount = count
        cachedUnreadCountRevision = revision
        return count
    }

    func replaceNotifications(_ notifications: [NotificationItem]) {
        guard !isPresentationSuspended else { return }
        resetAccountScopedCacheIfNeeded()
        repository.notifications = notifications.filter(isEnabled)
    }

    func clear() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        clearPresentation()
    }

    func suspendPresentation(retainingLocalItems: Bool = false) {
        isPresentationSuspended = true
        clearPresentation(retainingLocalItems: retainingLocalItems)
    }

    func resumePresentation() {
        isPresentationSuspended = false
    }

    func markRead(_ notificationID: UUID, generation: UUID?) async {
        guard currentNotification(id: notificationID, generation: generation)?.isRead == false else { return }
        await markRead([notificationID], generation: generation)
    }

    func markAllRead(generation: UUID?) async {
        await markRead(notifications.filter { !$0.isRead }.map(\.id), generation: generation)
    }

    private func markRead(_ notificationIDs: [UUID], generation: UUID?) async {
        guard let generation, readyGeneration == generation,
              !isMarkingRead, !notificationIDs.isEmpty else { return }
        guard let service = notificationService else {
            markReadError = "Couldn’t mark notifications as read. Try again."
            return
        }
        let ownerID = cachedUserID
        isMarkingRead = true
        markReadError = nil
        defer {
            if presentationGeneration == generation { isMarkingRead = false }
        }
        for id in notificationIDs {
            guard isCurrent(ownerID: ownerID, generation: generation) else { return }
            guard currentNotification(id: id, generation: generation)?.isRead == false else { continue }
            do {
                try await service.markRead(notificationID: id, ownerID: ownerID)
            } catch {
                guard isCurrent(ownerID: ownerID, generation: generation) else { return }
                markReadError = "Couldn’t mark notifications as read. Try again."
                return
            }
            guard isCurrent(ownerID: ownerID, generation: generation) else { return }
            // A fetch started before this acknowledgement may still contain the unread row.
            refreshRequestID = nil
            isRefreshing = false
            if let index = repository.notifications.firstIndex(where: { $0.id == id }) {
                repository.notifications[index].isRead = true
            }
        }
    }

    func route(for destination: NotificationDestination) -> NotificationRoute {
        switch destination.kind {
        case .friendRequests:
            return .friendRequests
        case .home, .unsupported:
            return .home
        case .leaderboard:
            var filters = LeaderboardFilters(exerciseID: destination.exerciseID)
            filters.rankingType = destination.rankingType ?? .absolute
            filters.gymID = destination.gymID
            filters.ageGroup = destination.ageGroup
            filters.sexCategory = destination.sexCategory
            if destination.videoBackedOnly == true { filters.verificationLevel = .videoVerified }
            return .leaderboard(filters)
        case .lift:
            return .profile(repository.currentProfile.id)
        case .profile:
            return .profile(destination.targetID)
        case .gym:
            return .gym(destination.gymID ?? destination.targetID)
        case .workoutTracker:
            return .tracker(destination.trackerStartsOnProgress ? .progress : .today)
        case .activeWorkout:
            return .activeWorkout
        case .forumPost:
            guard let targetID = destination.targetID else { return .home }
            return .forumPost(targetID, commentID: destination.commentID)
        }
    }

    private func isEnabled(_ notification: NotificationItem) -> Bool {
        switch notification.destination.kind {
        case .gym:
            return true
        default: return true
        }
    }

    private func resetAccountScopedCacheIfNeeded() {
        guard cachedUserID != repository.currentProfile.id else { return }
        clearPresentation()
    }

    private func isCurrent(ownerID: UUID, generation: UUID) -> Bool {
        !isPresentationSuspended && presentationGeneration == generation && repository.currentProfile.id == ownerID
    }

    private func clearPresentation(retainingLocalItems: Bool = false) {
        cachedUserID = repository.currentProfile.id
        presentationGeneration = UUID()
        refreshRequestID = nil
        isRefreshing = false
        isMarkingRead = false
        hasLoaded = false
        loadError = nil
        markReadError = nil
        clearNotificationCaches()
        if !retainingLocalItems { repository.notifications = [] }
    }

    private func clearNotificationCaches() {
        cachedUnreadCount = nil
        cachedUnreadCountRevision = nil
        cachedSortedNotifications = nil
        cachedSortedNotificationsRevision = nil
    }

    private static func persistedDeviceID() -> String {
        let key = "LiftRankPushDeviceID"
        if let value = UserDefaults.standard.string(forKey: key) { return value }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }
}
