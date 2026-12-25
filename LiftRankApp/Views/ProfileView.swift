import SwiftUI

enum ProfileSurface {
    case personal
    case `public`
}

struct ProfileView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.dismiss) var dismiss
    private let initialProfile: UserProfile
    var profileTargetID: UUID { initialProfile.id }
    var needsVisitorProfileCard: Bool { !isCurrentUser && !isOwnerPublicPreview && !appState.isDemoMode }
    var visitorProfileTaskID: String {
        "\(appState.remotePresentationGeneration).\(appState.currentProfile.id).\(profileTargetID).\(appState.canPresentRemoteData).\(appState.isBlocked(profileTargetID))"
    }
    var verifiedVisitorProfile: UserProfile? {
        guard appState.canPresentRemoteData, visitorCard?.requestKey == visitorProfileTaskID else { return nil }
        return visitorCard?.profile
    }
    var profile: UserProfile {
        if needsVisitorProfileCard { return verifiedVisitorProfile ?? initialProfile.redactingVisitorFields }
        guard isCurrentUser || initialProfile.id == appState.currentProfile.id else { return initialProfile }
        var current = appState.currentProfile
        if surface == .public {
            let privacy = appState.authenticatedPrivacy
            current.profileAudience = privacy.profileAudience
            current.hideBodyweight = privacy.bodyweightAudience != .publicProfile
            current.hideExactAge = privacy.ageBandAudience != .publicProfile
            current.hideCity = privacy.locationAudience != .publicProfile
            current.hideGym = privacy.gymAudience != .publicProfile
            current.hideLiftVideos = !privacy.showLiftVideos
        }
        return current
    }
    let surface: ProfileSurface
    var isCurrentUser: Bool { surface == .personal }
    var isMeTab: Bool { isCurrentUser && !showsDismissButton }
    var isOwnerPublicPreview: Bool { surface == .public && initialProfile.id == appState.currentProfile.id }
    // Even a self-profile opened from the feed must use visitor permissions.
    @State private var previewViewerID = UUID()
    var effectiveViewerID: UUID { isOwnerPublicPreview ? previewViewerID : appState.currentProfile.id }
    let showsDismissButton: Bool
    var onOpenPrivacy: (() -> Void)?
    @State var showingPhotoManager = false
    @State var selectedProfileSection: ProfileSection
    @State var showsProfileDetails = false
    @State var profileProgressExerciseID = ""
    @State var liftPresentation = ProfileLiftPresentation.empty
    @State var profileLoadError: String?
    @State var publicStanding: (requestKey: String, rank: Int?)?
    @State var sharedWorkoutStats: SharedWorkoutStats?
    @State var profileDataRequestID = UUID()
    @State var visitorCard: (requestKey: String, profile: UserProfile)?
    @State var isLoadingProfileData = true
    @State var submissionPendingDeletion: LiftSubmission?
    @State var submissionDeletionError: String?
    @State var isDeletingSubmission = false
    @State var showingPublicPreview = false
    @State var publicActionsAccessKey: String?
    @State var showingPreviewPrivacy = false
    @State var showingLiftComparison = false
    @State var profileFriendship: FriendRequest?
    @State var isUpdatingProfileFriendship = true
    @State var profileFriendshipError: String?
    @State var profileFriendshipRequestID = UUID()
    @State var confirmingProfileBlock = false
    @State var profileHistoryDateRange: ProfileHistoryDateRange = .allTime
    @State var profileHistoryType: ProfileHistoryType = .all
    @State var profileHistoryExercise = ""
    @State var profileSubmissionDateRange: ProfileHistoryDateRange = .allTime
    @State var profileSubmissionExercise = ""
    @State var showsAllProfileSubmissions = false
    @State var selectedTimelineWorkout: CompletedWorkout?
    @State var selectedProfileLiftHistory: TopLiftCardDestination?

    init(profile: UserProfile, surface: ProfileSurface, initialSection: ProfileSection = .overview, showsDismissButton: Bool = true, onOpenPrivacy: (() -> Void)? = nil) {
        self.initialProfile = profile
        self.surface = surface
        self.showsDismissButton = showsDismissButton
        self.onOpenPrivacy = onOpenPrivacy
        _selectedProfileSection = State(initialValue: initialSection)
    }

    init(profile: UserProfile, isCurrentUser: Bool, initialSection: ProfileSection = .overview) {
        self.init(profile: profile, surface: isCurrentUser ? .personal : .public, initialSection: initialSection)
    }

    var body: some View { featureBody }
}
