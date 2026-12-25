import SwiftUI

enum ProfileSection: String, CaseIterable, Identifiable, Hashable {
    case overview = "Overview"
    case prVideos = "PR videos"
    case training = "Strength"
    case awards = "Awards"
    case achievements = "Achievements"
    case history = "History"
    case timeline = "Timeline"
    case submissions = "Lift submissions"

    var id: String {
        switch self {
        case .overview: return "overview"
        case .prVideos: return "prVideos"
        case .training: return "training"
        case .awards: return "awards"
        case .achievements: return "achievements"
        case .history: return "history"
        case .timeline: return "timeline"
        case .submissions: return "submissions"
        }
    }
}

struct ProfileShareButton: View {
    @EnvironmentObject private var appState: AppState
    let profileID: UUID
    @State private var showingDemoNotice = false
    var body: some View {
        Group {
            if appState.isDemoMode {
                Button { showingDemoNotice = true } label: { icon }
                    .alert("Demo profile", isPresented: $showingDemoNotice) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Demo athletes don’t have a public link. With a public account, Share opens the iOS share sheet.")
                    }
            } else if let url = URL(string: "https://liftrivals.com/athletes/?id=\(profileID.uuidString.lowercased())") {
                ShareLink(item: url) { icon }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share public profile")
        .accessibilityIdentifier("profile.share")
    }

    private var icon: some View {
        Image(systemName: "square.and.arrow.up")
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.liftAccentText)
            .frame(width: LiftDesign.minimumTouchTarget, height: LiftDesign.minimumTouchTarget)
            .background(Color.liftCard, in: Circle())
            .contentShape(Circle())
    }
}

struct ProfileSectionNavigation: View {
    @Binding var selection: ProfileSection
    let sections: [ProfileSection]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(sections) { section in
                        let isSelected = selection == section
                        let title = section == .submissions ? "Lifts" : section == .prVideos ? "Videos" : section.rawValue
                        Button { selection = section } label: {
                            Text(title)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.liftText : Color.liftMuted)
                                .fixedSize()
                                .frame(minWidth: LiftDesign.minimumTouchTarget, minHeight: LiftDesign.minimumTouchTarget)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(isSelected ? Color.liftLime : Color.clear).frame(height: 2)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("profile.section.\(section.id)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(section.id)
                    }
                }
            }
            .onChange(of: selection, initial: true) { _, selected in
                proxy.scrollTo(selected.id)
            }
        }
        .accessibilityIdentifier("profile.sectionNavigation")
    }
}

extension ProfileView {
    // An authenticated card can be visible only to friends or gym members.
    private var publicActionsRequestKey: String? {
        guard appState.canPresentRemoteData, !appState.isBlocked(profileTargetID) else { return nil }
        if isMeTab {
            guard appState.authenticatedPrivacy.profileAudience == .publicProfile else { return nil }
        } else {
            guard !isCurrentUser, !isOwnerPublicPreview, !needsVisitorProfileCard || verifiedVisitorProfile != nil,
                  profile.profileAudience == .publicProfile else { return nil }
        }
        return "\(visitorProfileTaskID).\(profileDataRequestID)"
    }

    private var canUsePublicActions: Bool {
        guard let key = publicActionsRequestKey else { return false }
        return appState.isDemoMode || publicActionsAccessKey == key
    }

    var featureBody: some View {
        AppBackground {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                    if !isCurrentUser && appState.isBlocked(profileTargetID) {
                        blockedProfileState
                    } else if needsVisitorProfileCard && verifiedVisitorProfile == nil {
                        if isLoadingProfileData {
                            ProgressView("Checking profile access…")
                                .frame(maxWidth: .infinity, minHeight: 260)
                        } else if let profileLoadError {
                            LiftEmptyState(title: "Profile unavailable", message: profileLoadError,
                                           symbolName: "person.crop.circle.badge.exclamationmark",
                                           actionTitle: "Retry", action: { Task { await refreshProfileData(force: true) } })
                        } else if !appState.canPresentRemoteData {
                            Text("Profile access needs to be checked.").foregroundStyle(Color.liftMuted)
                        } else {
                            restrictedProfileState
                        }
                    } else if !isCurrentUser && !appState.competitionStore.canViewProfile(
                        profile,
                        viewerID: effectiveViewerID
                    ) {
                        restrictedProfileState
                    } else {
                        if isMeTab {
                            MeHubContentView(section: $selectedProfileSection, rank: currentPublicRank, canShare: canUsePublicActions) { profileDetails }
                        } else if !isCurrentUser || selectedProfileSection == .overview {
                            header
                        }
                        if !isCurrentUser && !isOwnerPublicPreview && profile.profileAudience == .publicProfile {
                            VStack(alignment: .leading, spacing: 8) {
                                (dynamicTypeSize >= .xxLarge
                                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                 : AnyLayout(HStackLayout(spacing: 8))) {
                                    profileFriendshipButton
                                    if canUsePublicActions {
                                        Button {
                                            showingLiftComparison = true
                                        } label: {
                                            Label("Compete", systemImage: "trophy.fill")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        .buttonStyle(LiftCompactProminentButtonStyle())
                                        .accessibilityIdentifier("profile.compareLifts")
                                        ProfileShareButton(profileID: profileTargetID)
                                    }
                                }
                                if let profileFriendshipError {
                                    Text(profileFriendshipError)
                                        .font(.caption)
                                        .foregroundStyle(Color.liftRed)
                                        .accessibilityIdentifier("profile.friendshipError")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .task(id: visitorProfileTaskID) {
                                await updateProfileFriendship(performAction: false)
                            }
                        }
                        if let profileLoadError {
                            LiftEmptyState(
                                title: "Couldn't load training data",
                                message: profileLoadError,
                                symbolName: "wifi.exclamationmark",
                                actionTitle: "Retry",
                                action: { Task { await refreshProfileData(force: true) } },
                                compact: true
                            )
                        }
                        if !isMeTab && (isCurrentUser || !liftPresentation.lifts.isEmpty) {
                            ProfileSectionNavigation(
                                selection: $selectedProfileSection,
                                sections: isCurrentUser
                                    ? [.overview, .submissions, .prVideos, .history, .training]
                                    : [.overview, .submissions, .prVideos, .achievements]
                            )
                        }
                        if selectedProfileSection == .overview, !isCurrentUser, (!isOwnerPublicPreview || appState.authenticatedPrivacy.sharesWorkoutStatsPublicly), let sharedWorkoutStats {
                            LiftCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Shared training")
                                        .font(.headline)
                                    (dynamicTypeSize >= .xxLarge
                                     ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                     : AnyLayout(HStackLayout(spacing: 18))) {
                                        VStack(alignment: .leading) {
                                            Text(sharedWorkoutStats.workoutCount.formatted())
                                                .font(.title2.weight(.bold))
                                            Text("Workouts logged")
                                                .font(.caption)
                                        }
                                        VStack(alignment: .leading) {
                                            Text(sharedWorkoutStats.recentWorkoutCount.formatted())
                                                .font(.title2.weight(.bold))
                                            Text("Last 7 days")
                                                .font(.caption)
                                        }
                                    }
                                    if let latestWorkoutAt = sharedWorkoutStats.latestWorkoutAt {
                                        Text("Latest workout · \(latestWorkoutAt.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.caption)
                                    }
                                    Text("Self-reported workout log · shared by this athlete")
                                        .font(.caption)
                                        .foregroundStyle(Color.liftMuted)
                                }
                            }
                            .accessibilityIdentifier("profile.sharedWorkoutStats")
                        }
                        if !isCurrentUser && isLoadingProfileData {
                            ProgressView("Loading training…")
                                .frame(maxWidth: .infinity)
                        }
                        if !isCurrentUser && !isLoadingProfileData && liftPresentation.lifts.isEmpty && sharedWorkoutStats == nil && profileLoadError == nil {
                            let statsArePrivate = isOwnerPublicPreview
                                && (appState.authenticatedPrivacy.workoutStatsAudience ?? .privateProfile) == .privateProfile
                            LiftEmptyState(
                                title: statsArePrivate ? "Workout stats are private" : "No training shared",
                                message: statsArePrivate
                                    ? "Your workout counts and latest workout date are hidden from visitors."
                                    : "No lifts or workout stats are shared with visitors.",
                                symbolName: statsArePrivate ? "lock.fill" : "eye.slash",
                                compact: true
                            )
                            .accessibilityIdentifier("profile.noPublicData")
                        }
                        if isCurrentUser || !liftPresentation.lifts.isEmpty {
                        Group {
                            switch selectedProfileSection {
                            case .overview:
                                if !isMeTab { summary(presentation: liftPresentation) }
                            case .awards:
                                if isMeTab { AwardsContent() }
                            case .achievements:
                                if !isCurrentUser { athleteDetails(presentation: liftPresentation) }
                            case .prVideos:
                                ProfileLiftVideosSection(profile: profile, isCurrentUser: isCurrentUser, prefilteredLifts: liftPresentation.lifts)
                            case .training:
                                if isCurrentUser {
                                    Button("Open strength progress") {
                                        appState.router.progressCategory = .strength
                                        appState.trainingTrackerStartOnProgress = true
                                        appState.requestedTrackerSegment = "Progress"
                                        appState.selectedTab = 2
                                    }
                                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                                    DisclosureGroup("Profile strength details") { athleteDetails(presentation: liftPresentation) }
                                }
                            case .submissions:
                                recentSubmissions(profileLifts: liftPresentation.lifts)

                            case .history:
                                if isCurrentUser { trainingHistory }
                            case .timeline:
                                if isCurrentUser { profileTimeline }
                            }

                        }
                        }
                    }
                }
                .padding(.horizontal, LiftDesign.screenHorizontalPadding)
                .padding(.vertical, 20)
                .padding(.bottom, 24)
                .id("profile-content-top")
            }
            .onChange(of: selectedProfileSection) {
                proxy.scrollTo("profile-content-top", anchor: .top)
            }
            .refreshable {
                await refreshProfileData(force: true)
                if !isUpdatingProfileFriendship {
                    await updateProfileFriendship(performAction: false)
                }
            }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isOwnerPublicPreview {
                    VStack(spacing: 4) {
                        Label("Viewing as a public visitor", systemImage: "eye")
                            .font(.subheadline.weight(.semibold))
                        Button("Manage visibility") {
                            if let onOpenPrivacy { onOpenPrivacy() }
                            else { showingPreviewPrivacy = true }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.liftAccentText)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                        .accessibilityIdentifier("profile.manageVisibility")
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, LiftDesign.screenHorizontalPadding)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
                }
            }
            .sheet(isPresented: $showingPreviewPrivacy) {
                SettingsView(initialSection: .privacy, fromPublicPreview: true)
            }
            .sheet(isPresented: $showingPhotoManager) {
                ProfilePhotoManagerView()
                    .environmentObject(appState)
            }
            .sheet(isPresented: $showingPublicPreview) {
                NavigationStack {
                    ProfileView(profile: profile, surface: .public)
                        .environmentObject(appState)
                }
                .presentationDetents([.large])
            }
            .sheet(item: $selectedTimelineWorkout) { workout in
                CompletedWorkoutDetailView(workout: workout)
                    .environmentObject(appState)
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $showingLiftComparison) {
                if !isCurrentUser && canUsePublicActions {
                    NavigationStack {
                        CompeteView(route: CompeteRoute(screen: .headToHead, secondID: profileTargetID), showsClose: true)
                    }
                }
            }
            .sheet(item: $selectedProfileLiftHistory) { destination in
                if !needsVisitorProfileCard || verifiedVisitorProfile != nil {
                    TopLiftCardDetailSheet(destination: destination)
                        .environmentObject(appState)
                        .presentationDetents([.large])
                }
            }
            .navigationTitle(isCurrentUser ? (selectedProfileSection == .history ? "Workout history" : selectedProfileSection.rawValue) : isOwnerPublicPreview ? "Public preview" : "Public profile")
            .navigationBarTitleDisplayMode(.inline)
            .tint(Color.liftAccentText)
            .toolbar(isMeTab ? .hidden : .visible, for: .navigationBar)
            .navigationBarBackButtonHidden(!isCurrentUser && (showsDismissButton || isOwnerPublicPreview))
            .toolbar {
                if isOwnerPublicPreview {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Exit preview") { dismiss() }
                            .accessibilityIdentifier("profile.exitPreview")
                    }
                } else if !isCurrentUser && showsDismissButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                    }
                }
                if isCurrentUser && !isMeTab {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            appState.showingSubmitSheet = true
                        } label: {
                            Label("Submit lift", systemImage: "plus.circle.fill")
                        }
                        .accessibilityLabel("Submit a lift")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showingPublicPreview = true
                            } label: {
                                Label("View as public", systemImage: "eye")
                            }
                            Button {
                                appState.showingSettings = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                            }
                        } label: {
                            Label("Profile actions", systemImage: "gearshape.circle.fill")
                        }
                        .accessibilityLabel("Profile actions")
                    }
                } else if !isCurrentUser && !isOwnerPublicPreview {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Report athlete", role: .destructive) {
                                appState.selectedReportProfile = profile
                            }
                            .accessibilityIdentifier("profile.reportAthlete")
                            Button(appState.isBlocked(profile.id) ? "Unblock athlete" : "Block athlete", role: appState.isBlocked(profile.id) ? nil : .destructive) {
                                if appState.isBlocked(profile.id) {
                                    appState.setBlocked(profile.id, blocked: false)
                                } else {
                                    confirmingProfileBlock = true
                                }
                            }
                            .accessibilityIdentifier(appState.isBlocked(profile.id) ? "profile.unblockAthlete" : "profile.blockAthlete")
                        } label: { Image(systemName: "ellipsis.circle.fill") }
                        .accessibilityLabel("Athlete options")
                        .accessibilityIdentifier("profile.athleteOptions")
                        .accessibilityValue(appState.isBlocked(profile.id) ? "Blocked" : "Not blocked")
                    }
                }
            }
        }
        .task(id: visitorProfileTaskID) {
            await refreshProfileData(force: false)
        }
        .task(id: publicActionsRequestKey) {
            publicActionsAccessKey = nil
            guard !appState.isDemoMode, let key = publicActionsRequestKey else { return }
            do {
                let allowed = try await appState.profileStore.hasPublicProfileLink(userID: profileTargetID)
                guard !Task.isCancelled, key == publicActionsRequestKey, allowed else { return }
                publicActionsAccessKey = key
            } catch {
                // Leave public-only actions hidden when visibility cannot be confirmed.
                return
            }
        }
        .onChange(of: appState.competitionStore.liftsRevision) { _, _ in
            Task { await refreshVisibleProfileLifts() }
        }
        .onChange(of: appState.competitionStore.playbackAccessGeneration) { _, _ in
            if needsVisitorProfileCard { Task { await refreshVisibleProfileLifts() } }
        }
        .onChange(of: appState.authenticatedPrivacy) { _, _ in
            Task { await refreshProfileData(force: false) }
        }
        .alert(submissionPendingDeletion?.requiresCoordinatedRemoval == true ? "Remove submission and video?" : "Permanently delete submission?", isPresented: Binding(
            get: { submissionPendingDeletion != nil },
            set: { if !$0 { submissionPendingDeletion = nil } }
        ), presenting: submissionPendingDeletion) { lift in
            Button("Cancel", role: .cancel) {
                submissionPendingDeletion = nil
            }
            Button(lift.requiresCoordinatedRemoval ? "Remove submission" : "Delete permanently", role: .destructive) {
                Task { await deleteSubmission(lift) }
            }
        } message: { lift in
            if lift.requiresCoordinatedRemoval {
                Text("Remove \(lift.exerciseName)? This removes the lift and its video. This cannot be undone.")
            } else {
                Text("Delete \(lift.exerciseName)? This permanently removes the submission and cannot be undone.")
            }
        }
        .alert("Submission not deleted", isPresented: Binding(
            get: { submissionDeletionError != nil },
            set: { if !$0 { submissionDeletionError = nil } }
        )) {
            Button("OK", role: .cancel) { submissionDeletionError = nil }
        } message: {
            Text(submissionDeletionError ?? "Try again.")
        }
        .confirmationDialog("Block this athlete?", isPresented: $confirmingProfileBlock, titleVisibility: .visible) {
            Button("Block athlete", role: .destructive) {
                appState.setBlocked(profile.id, blocked: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won’t see this athlete’s profile, lifts, or activity until you unblock them.")
        }
    }

    private func refreshProfileData(force: Bool) async {
        let requestingUserID = appState.currentProfile.id
        let accessKey = visitorProfileTaskID
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        profileDataRequestID = requestID
        isLoadingProfileData = true
        defer {
            if profileDataRequestID == requestID { isLoadingProfileData = false }
        }
        profileLoadError = nil
        publicStanding = nil
        if !force || needsVisitorProfileCard { sharedWorkoutStats = nil }
        if needsVisitorProfileCard {
            visitorCard = nil
            liftPresentation = .empty
            selectedProfileLiftHistory = nil
            showingLiftComparison = false
            let requestKey = visitorProfileTaskID
            guard appState.canPresentRemoteData, !appState.isBlocked(profileTargetID) else { return }
            do {
                let card = try await appState.profileStore.publicProfile(userID: profileTargetID)
                guard profileDataRequestID == requestID, visitorProfileTaskID == requestKey,
                      !Task.isCancelled, let card else { return }
                visitorCard = (requestKey, card)
            } catch {
                guard profileDataRequestID == requestID, visitorProfileTaskID == requestKey,
                      !Task.isCancelled else { return }
                appState.competitionStore.invalidatePlaybackURLs()
                profileLoadError = appState.userMessage(error)
                return
            }
        }
        var authorizedSubmissions: [LiftSubmission]?
        if !isCurrentUser && appState.canPresentRemoteData && !appState.isDemoMode {
            do {
                authorizedSubmissions = try await appState.competitionStore.refreshProfileSubmissions(for: profile.id)
            } catch {
                guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, appState.currentProfile.id == requestingUserID,
                      !Task.isCancelled else { return }
                profileLoadError = appState.userMessage(error)
            }
        }
        guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, appState.currentProfile.id == requestingUserID,
                      !Task.isCancelled else { return }
        await refreshVisibleProfileLifts(authorizedSubmissions: authorizedSubmissions)
        guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, appState.currentProfile.id == requestingUserID,
                      !Task.isCancelled else { return }
        let showsPublicStats = appState.authenticatedPrivacy.sharesWorkoutStatsPublicly
        if !isCurrentUser && (!isOwnerPublicPreview || showsPublicStats) && appState.canPresentRemoteData && !appState.isDemoMode {
            do {
                let stats = try await appState.profileStore.sharedWorkoutStats(userID: profile.id)
                guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, appState.currentProfile.id == requestingUserID,
                      !Task.isCancelled else { return }
                sharedWorkoutStats = stats
            } catch {
                guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, appState.currentProfile.id == requestingUserID,
                      !Task.isCancelled else { return }
                profileLoadError = appState.userMessage(error)
            }
        }
        if isCurrentUser {
            await appState.refreshProductionLifts(force: force)
        }
        if profileDataRequestID == requestID, accessKey == visitorProfileTaskID, !Task.isCancelled,
           appState.canPresentRemoteData, !appState.isBlocked(profileTargetID) {
            do {
                let rank = try await appState.publicTotalRank(for: profileTargetID)
                guard profileDataRequestID == requestID, accessKey == visitorProfileTaskID, !Task.isCancelled else { return }
                publicStanding = (accessKey, rank)
            } catch {
                guard profileDataRequestID == requestID else { return }
                publicStanding = nil
            }
        }
    }

    @MainActor
    private func deleteSubmission(_ lift: LiftSubmission) async {
        isDeletingSubmission = true
        submissionPendingDeletion = nil
        let error = await appState.removeSubmission(lift)
        isDeletingSubmission = false
        if let error {
            submissionDeletionError = error
        } else {
            await refreshVisibleProfileLifts()
        }
    }
}
