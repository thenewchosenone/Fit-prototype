import SwiftUI

struct HomeView: View {
    var isActiveTab = true
    @EnvironmentObject var appState: AppState
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @State var showingNotifications = false
    @State var showingStreak = false
    @State var showingWeeklyReview = false
    @State var reviewSetup: ExerciseHistorySetupFilter = .all
    @State var showingAwards = false
    @State var selectedBodyweightEntry: BodyweightEditorPresentation?

    var body: some View { featureBody }
}
