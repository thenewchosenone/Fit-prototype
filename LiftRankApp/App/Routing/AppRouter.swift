import Combine
import Foundation

enum AppTab: Int, CaseIterable, Hashable {
    case home
    case leaderboards
    case track
    case profile
    case forum
}

enum AppSheet: Identifiable, Hashable {
    case submitLift
    case friendRequests
    case compete(CompeteRoute)
    case leaderboardFilters
    case editProfile
    case moderatorReview
    case settings(SettingsSection?)
    case requestGym
    case recentPR(LiftSubmission)
    case reportLift(LiftSubmission)
    case reportProfile(UserProfile)
    case profile(UserProfile)
    case gym(Gym)

    var id: String {
        switch self {
        case .friendRequests: return "friend-requests"
        case .compete(let route):
            return "compete-\(route.hashValue)"
        case .submitLift: return "submit-lift"
        case .leaderboardFilters: return "leaderboard-filters"
        case .editProfile: return "edit-profile"
        case .moderatorReview: return "moderator-review"
        case .settings(let section): return "settings-\(section?.rawValue ?? "all")"
        case .requestGym: return "request-gym"
        case .recentPR(let lift): return "recent-pr-\(lift.id)"
        case .reportLift(let lift): return "report-lift-\(lift.id)"
        case .reportProfile(let profile): return "report-profile-\(profile.id)"
        case .profile(let profile): return "profile-\(profile.id)"
        case .gym(let gym): return "gym-\(gym.id)"
        }
    }
}

enum AppCover: String, Identifiable, Hashable {
    case authentication
    case activeWorkout

    var id: String { rawValue }
}

@MainActor
final class AppRouter: ObservableObject {
    @Published var selectedTab: AppTab = .home
    @Published var trackerSection: TrackerSection = .today
    @Published var progressCategory: TrackerProgressCategory?
    @Published var forumPostToOpen: UUID?
    @Published var forumCommentToOpen: UUID?
    @Published var sheet: AppSheet?
    @Published var cover: AppCover?

    func setSheet(_ destination: AppSheet, isPresented: Bool) {
        if isPresented {
            sheet = destination
        } else if sheet == destination {
            sheet = nil
        }
    }

}
