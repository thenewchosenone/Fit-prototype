import SwiftUI

struct FollowingFeedView<Fallback: View>: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: (key: AccessKey, items: [FollowingFeedEvent], next: FollowingFeedCursor?)?
    @State private var unsupportedKey: AccessKey?
    @State private var requestID = UUID()
    @State private var destinationID = UUID()
    @State private var isLoading = false
    @State private var isOpening = false
    @State private var message: String?
    private let openDiscussion: (ForumPost) -> Void
    private let fallback: () -> Fallback

    init(openDiscussion: @escaping (ForumPost) -> Void, @ViewBuilder fallback: @escaping () -> Fallback) {
        self.openDiscussion = openDiscussion
        self.fallback = fallback
    }

    private struct AccessKey: Equatable {
        let viewerID: UUID
        let accountGeneration: Int
        let presentationGeneration: UUID
        let blocks: Set<UserBlockRecord>
        let canRead: Bool
    }

    private var accessKey: AccessKey {
        AccessKey(viewerID: appState.currentProfile.id,
                  accountGeneration: appState.sessionStore.accountGeneration,
                  presentationGeneration: appState.remotePresentationGeneration,
                  blocks: Set(appState.accountSocialStore.blocks),
                  canRead: scenePhase == .active && appState.router.selectedTab == .forum && appState.canPresentRemoteData)
    }

    var body: some View {
        VStack(spacing: 0) {
            if appState.isDemoMode {
                fallback()
            } else if accessKey.canRead, unsupportedKey == accessKey {
                VStack(spacing: 0) {
                    Text("Showing available community and friend activity.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                        .padding(LiftDesign.screenHorizontalPadding)
                    fallback()
                }
            } else {
                timeline
            }
        }
        .task(id: accessKey) { await load() }
        .onDisappear {
            requestID = UUID()
            destinationID = UUID()
            snapshot = nil
            unsupportedKey = nil
            message = nil
            isOpening = false
            isLoading = false
        }
    }

    private var timeline: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !accessKey.canRead || (snapshot == nil && message == nil) {
                    ProgressView("Checking Following access…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else if let message {
                    LiftEmptyState(title: "Following unavailable", message: message,
                                   actionTitle: "Retry", action: { Task { await load() } })
                } else if let snapshot, snapshot.key == accessKey {
                    let visible = snapshot.items.filter { !appState.isBlocked($0.actorID) }
                    if isOpening { ProgressView("Checking access…") }
                    if visible.isEmpty {
                        LiftEmptyState(title: "No activity yet",
                                       message: "Discussions from your communities and activity shared by friends appear here.")
                    }
                    ForEach(visible) { event in
                        eventRow(event)
                        Divider().overlay(Color.liftSeparator)
                    }
                    if let cursor = snapshot.next {
                        Button(isLoading ? "Loading activity…" : "Load more activity") {
                            Task { await load(after: cursor) }
                        }
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                        .disabled(isLoading || isOpening)
                        .accessibilityIdentifier("forum.following.loadMore")
                    }
                }
            }
            .padding(LiftDesign.screenHorizontalPadding)
            .padding(.bottom, 60)
        }
        .refreshable { await load() }
        .accessibilityIdentifier("forum.following.timeline")
    }

    private func eventRow(_ event: FollowingFeedEvent) -> some View {
        Button {
            Task { await open(event) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(event.source.label, systemImage: event.source.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                Text(event.title.isEmpty ? event.source.label : event.title)
                    .font(.headline)
                    .foregroundStyle(Color.liftText)
                Text(event.actorName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftText)
                Text(event.source == .discussion ? "From a community you joined" : "Shared by a friend")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                Text("Audience · \(event.audience.label)")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                if let proof = event.proof {
                    Text(proof.label).font(.caption.weight(.semibold)).foregroundStyle(Color.liftMuted)
                }
                Text(event.occurredAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                Label(event.destination.label, systemImage: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isOpening || isLoading)
        .accessibilityIdentifier("forum.following.event.\(event.id)")
    }

    private func load(after cursor: FollowingFeedCursor? = nil) async {
        let key = accessKey
        guard key.canRead, !appState.isDemoMode else {
            snapshot = nil
            unsupportedKey = nil
            message = nil
            isLoading = false
            return
        }
        if let cursor {
            guard !isLoading, !isOpening, snapshot?.key == key, snapshot?.next == cursor else { return }
        } else {
            snapshot = nil
            unsupportedKey = nil
            destinationID = UUID()
            isOpening = false
        }
        let request = UUID()
        requestID = request
        message = nil
        isLoading = true
        func isCurrent() -> Bool { !Task.isCancelled && requestID == request && accessKey == key }
        defer { if isCurrent() { isLoading = false } }
        do {
            let page = try await appState.forumStore.followingFeed(viewerID: key.viewerID, cursor: cursor)
            guard isCurrent() else { return }
            if page.restartRequired {
                await load()
                return
            }
            let previous = snapshot?.items ?? []
            let seen = Set(previous.map(\.id))
            guard page.items.allSatisfy({ !seen.contains($0.id) }) else {
                throw LiftRankServiceError.server("Following changed while you were reading. Refresh to try again.")
            }
            // Retain the full page position even when local blocks hide rows.
            snapshot = (key, previous + page.items, page.nextCursor)
        } catch FollowingFeedUnavailable.readerMissing {
            guard isCurrent() else { return }
            snapshot = nil
            unsupportedKey = key
        } catch {
            guard isCurrent() else { return }
            snapshot = nil
            message = appState.userMessage(error)
        }
    }

    private func open(_ event: FollowingFeedEvent) async {
        let key = accessKey
        guard key.canRead, snapshot?.key == key, snapshot?.items.contains(event) == true,
              !isOpening, !isLoading, !appState.isBlocked(event.actorID) else { return }
        let request = UUID()
        destinationID = request
        isOpening = true
        func isCurrent() -> Bool {
            !Task.isCancelled && destinationID == request && accessKey == key &&
                !appState.isBlocked(event.actorID)
        }
        defer { if isCurrent() { isOpening = false } }
        do {
            switch event.destination {
            case .discussion(let postID):
                let thread = try await appState.forumStore.thread(postID: postID, viewerID: key.viewerID)
                guard isCurrent() else { return }
                guard let post = thread?.post, post.id == postID, post.authorID == event.actorID,
                      post.communityID == event.communityID else { throw LiftRankServiceError.permissionDenied }
                openDiscussion(post)
            case .lift(let liftID):
                let lift = try await appState.serviceContainer.lifts.submission(id: liftID, ownerID: event.actorID, viewerID: key.viewerID)
                guard isCurrent() else { return }
                guard let lift, lift.id == liftID, lift.userID == event.actorID,
                      lift.visibility == .publicLift, !lift.hasUnavailableStatus else { throw LiftRankServiceError.permissionDenied }
                appState.router.sheet = .recentPR(lift)
            case .athlete(let athleteID):
                let profile = try await appState.profileStore.publicProfile(userID: athleteID)
                guard isCurrent() else { return }
                guard let profile, profile.id == athleteID, athleteID == event.actorID else {
                    throw LiftRankServiceError.permissionDenied
                }
                appState.router.sheet = .profile(profile)
            }
        } catch {
            guard isCurrent() else { return }
            snapshot = nil
            message = "This activity could not be opened. Refresh to check whether it is still available."
        }
    }
}

private extension FollowingFeedEvent.Source {
    var label: String {
        switch self {
        case .discussion: "Community discussion"
        case .lift: "Top lift"
        case .workoutShare: "Workout share"
        }
    }

    var symbol: String {
        switch self {
        case .discussion: "bubble.left"
        case .lift: "dumbbell.fill"
        case .workoutShare: "figure.strengthtraining.traditional"
        }
    }
}

private extension FollowingFeedEvent.Audience {
    var label: String {
        switch self {
        case .community: "Community"
        case .public: "Public"
        case .friends: "Friends"
        case .gym: "Gym members"
        }
    }
}

private extension FollowingFeedEvent.Proof {
    var label: String {
        switch self {
        case .videoBacked: "Video-backed"
        case .selfReported: "Self-reported"
        case .unknown: "Evidence status unavailable"
        }
    }
}

private extension FollowingFeedEvent.Destination {
    var label: String {
        switch self {
        case .discussion: "View discussion"
        case .lift: "View lift"
        case .athlete: "View athlete"
        }
    }
}
