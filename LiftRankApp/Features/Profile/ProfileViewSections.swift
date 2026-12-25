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
                        let canReadShares = !isCurrentUser && appState.canPresentRemoteData && !appState.isDemoMode
                        if !isMeTab && (isCurrentUser || !liftPresentation.lifts.isEmpty || canReadShares) {
                            ProfileSectionNavigation(
                                selection: $selectedProfileSection,
                                sections: isCurrentUser
                                    ? [.overview, .submissions, .prVideos, .history, .training]
                                    : (canReadShares ? [.overview, .submissions, .prVideos, .history, .achievements] : [.overview, .submissions, .prVideos, .achievements])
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
                        if selectedProfileSection == .overview && !isCurrentUser && !isLoadingProfileData && liftPresentation.lifts.isEmpty && sharedWorkoutStats == nil && profileLoadError == nil {
                            let statsArePrivate = isOwnerPublicPreview
                                && (appState.authenticatedPrivacy.workoutStatsAudience ?? .privateProfile) == .privateProfile
                            LiftEmptyState(
                                title: statsArePrivate ? "Workout stats are private" : "No lifts or stats shared",
                                message: statsArePrivate
                                    ? "Your workout counts and latest workout date are hidden from visitors."
                                    : "No lifts or workout stats are shared with visitors.",
                                symbolName: statsArePrivate ? "lock.fill" : "eye.slash",
                                compact: true
                            )
                            .accessibilityIdentifier("profile.noPublicData")
                        }
                        if isCurrentUser || !liftPresentation.lifts.isEmpty || (canReadShares && selectedProfileSection == .history) {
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
                                if appState.canPresentRemoteData && !appState.isDemoMode {
                                    ProfileCompletedLifts(
                                        ownerID: profileTargetID, viewerID: appState.currentProfile.id,
                                        generation: appState.remotePresentationGeneration, publicPreview: isOwnerPublicPreview
                                    )
                                    .id("\(profileTargetID).\(appState.currentProfile.id).\(appState.remotePresentationGeneration).lifts")
                                }
                                if isCurrentUser { trainingHistory }
                                else if canReadShares {
                                    SharedProfileWorkouts(
                                        ownerID: profileTargetID, viewerID: appState.currentProfile.id,
                                        generation: appState.remotePresentationGeneration, publicPreview: isOwnerPublicPreview
                                    )
                                    .id("\(profileTargetID).\(appState.currentProfile.id).\(appState.remotePresentationGeneration)")
                                }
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

private struct SharedProfileWorkouts: View {
    @EnvironmentObject private var appState: AppState
    let ownerID: UUID
    let viewerID: UUID
    let generation: UUID
    let publicPreview: Bool
    @State private var rows: [SharedWorkout] = []
    @State private var cursor: SharedWorkoutCursor?
    @State private var loading = false
    @State private var failed = false
    @State private var selected: SharedWorkout?

    private var current: Bool {
        appState.canPresentRemoteData && !appState.isDemoMode && appState.currentProfile.id == viewerID
            && appState.remotePresentationGeneration == generation && !appState.isBlocked(ownerID)
            && (ownerID == viewerID) == publicPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shared workouts").font(.headline)
                Spacer()
                Button("Refresh") { Task { await load() } }.disabled(loading)
            }
            if failed {
                Text("Couldn’t confirm shared workouts. Refresh to try again.")
            } else if rows.isEmpty && !loading {
                Text("No workouts shared with this audience.").foregroundStyle(Color.liftMuted)
            }
            ForEach(rows) { workout in
                Button { Task { await load(workoutID: workout.id) } } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(workout.title).font(.subheadline.bold())
                            Text("\(workout.completedAt.formatted(date: .abbreviated, time: .shortened)) · \(workout.audience.label)")
                                .font(.caption).foregroundStyle(Color.liftMuted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(loading)
            }
            if loading { ProgressView() }
            if let cursor {
                Button("Load older workouts") { Task { await load(before: cursor) } }.disabled(loading)
            }
        }
        .padding(14).liftSurface()
        .task { await load() }
        .sheet(item: $selected) { workout in
            NavigationStack {
                List {
                    if current {
                        Section {
                            Text(workout.completedAt.formatted())
                            Text("\((workout.duration / 60).formatted(.number.precision(.fractionLength(0)))) min · \(workout.audience.label)")
                            if !workout.detail.isEmpty { Text(workout.detail) }
                        }
                        ForEach(workout.exercises) { exercise in
                            Section(exercise.exerciseName) {
                                ForEach(workout.sets.filter { $0.prescriptionID == exercise.id }) { set in
                                    Text(setDescription(set, exercise: exercise))
                                }
                            }
                        }
                    }
                }
                .navigationTitle(current ? workout.title : "Workout")
                .toolbar { Button("Done") { selected = nil } }
            }
        }
    }

    private func setDescription(_ set: SharedWorkout.SetRecord, exercise: SharedWorkout.Exercise) -> String {
        let timed = ExerciseTrackingKind(exercise.trackingType ?? "").usesDuration
        var parts = ["\(set.isWarmup ? "Warmup" : "Set") \(set.setNumber)"]
        if let weight = set.weight { parts.append("\(weight.formatted()) \(set.recordedUnit.shortLabel)") }
        parts.append("\(set.reps) \(timed ? "sec" : "reps")")
        if let rpe = set.rpe { parts.append("RPE \(rpe.formatted())") }
        return parts.joined(separator: " · ")
    }

    private func load(before: SharedWorkoutCursor? = nil, workoutID: UUID? = nil) async {
        guard current, !loading else { return }
        loading = true
        defer { loading = false }
        if before == nil && workoutID == nil { rows = []; cursor = nil }
        failed = false
        do {
            let page = try await appState.serviceContainer.workoutSync.profileSharedWorkouts(
                ownerID: ownerID, viewerID: viewerID, before: before, limit: workoutID == nil ? 10 : 1,
                workoutID: workoutID, publicPreview: publicPreview
            )
            guard current, !Task.isCancelled else { return }
            if let workoutID {
                guard let fresh = page.workouts.first, fresh.id == workoutID else { throw WorkoutSharingError.invalidResponse }
                selected = fresh
                rows = rows.map { $0.id == workoutID ? fresh : $0 }
            } else {
                guard Set(rows.map(\.id)).isDisjoint(with: page.workouts.map(\.id)) else { throw WorkoutSharingError.invalidResponse }
                rows += page.workouts
                cursor = page.nextCursor
            }
        } catch {
            rows = []
            cursor = nil
            selected = nil
            failed = true
        }
    }
}

private struct ProfileCompletedLifts: View {
    @EnvironmentObject private var appState: AppState
    let ownerID: UUID
    let viewerID: UUID
    let generation: UUID
    let publicPreview: Bool
    @State private var page: CompletedLiftPage?
    @State private var rows: [CompletedLiftRecord] = []
    @State private var expanded = false
    @State private var loading = false
    @State private var failed = false
    @State private var confirmPublishing = false
    @State private var confirmation: CompletedLiftRecord?

    private var current: Bool {
        appState.canPresentRemoteData && !appState.isDemoMode && appState.currentProfile.id == viewerID
            && appState.remotePresentationGeneration == generation && !appState.isBlocked(ownerID)
    }

    var body: some View {
        DisclosureGroup("Completed lifts", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                if failed {
                    Text("Couldn’t confirm lift privacy. Refresh before making another change.")
                } else if let page {
                    if page.canEditPrivacy {
                        Text("Profile publishing is \(page.publicByDefault ? "on" : "off"). Private sets are hidden from visitors, including in shared workouts. Sharing a workout is a separate choice.")
                        Button(page.publicByDefault ? "Stop publishing completed lifts" : "Publish completed lifts…") {
                            confirmPublishing = true
                        }
                        .confirmationDialog("Change completed lift visibility?", isPresented: $confirmPublishing, titleVisibility: .visible) {
                            Button(page.publicByDefault ? "Stop publishing" : "Publish nonprivate lifts") {
                                Task { await update(page: page, record: nil) }
                            }
                        } message: {
                            Text("Applies to past and future completed lifts on your profile. Separately shared workouts and submitted lifts keep their own audiences.")
                        }
                    }
                    if rows.isEmpty { Text("No completed lifts to show.").foregroundStyle(Color.liftMuted) }
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.exerciseName).font(.subheadline.bold())
                            Text(summary(row)).font(.caption)
                            if row.canEditPrivacy {
                                Button(row.isPrivate ? "Remove private setting…" : "Make set private") {
                                    confirmation = row
                                }
                            }
                        }
                    }
                    if let next = page.nextCursor {
                        Button("Load older sets") { Task { await load(before: next) } }
                    }
                }
                if loading { ProgressView() }
                else { Button("Refresh completed lifts") { Task { await load() } } }
            }
            .font(.subheadline).disabled(loading).padding(.top, 8)
        }
        .padding(14).liftSurface()
        .task(id: expanded) { if expanded { await load() } }
        .confirmationDialog("Change set privacy?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { row in
            Button(row.isPrivate ? "Remove private setting" : "Make set private") {
                if let page { Task { await update(page: page, record: row) } }
            }
        } message: { row in
            Text(row.isPrivate ? "This set may become visible on your profile or in a shared workout." : "Hide this set from completed lift lists and shared workout details. Separate lift submissions are unaffected.")
        }
    }

    private func summary(_ row: CompletedLiftRecord) -> String {
        var parts = [row.completedAt.formatted(date: .abbreviated, time: .omitted), "\(row.isWarmup ? "Warmup" : "Set") \(row.setNumber)"]
        if let kg = row.weightKilograms {
            parts.append(MeasurementFormatting.formatDisplayedWeight(kg, unit: appState.currentProfile.preferredUnit))
        }
        if let seconds = row.seconds { parts.append("\(seconds) sec") }
        if let reps = row.reps { parts.append("\(reps) reps") }
        return parts.joined(separator: " · ")
    }

    private func load(before: CompletedLiftCursor? = nil) async {
        guard current, !loading else { return }
        loading = true
        defer { loading = false }
        if before == nil { rows = []; page = nil }
        do {
            let result = try await appState.serviceContainer.workoutSync.profileCompletedLifts(
                ownerID: ownerID, viewerID: viewerID, before: before, publicPreview: publicPreview
            )
            guard current, !Task.isCancelled else { return }
            guard (page == nil || page?.publicByDefault == result.publicByDefault),
                  Set(rows.map(\.id)).isDisjoint(with: result.records.map(\.id)) else { throw WorkoutSharingError.invalidResponse }
            rows += result.records
            page = result
            failed = false
        } catch {
            rows = []
            page = nil
            failed = true
        }
    }

    private func update(page: CompletedLiftPage, record: CompletedLiftRecord?) async {
        guard current, viewerID == ownerID, !publicPreview, page.canEditPrivacy, !loading, !failed else { return }
        loading = true
        do {
            let service = appState.serviceContainer.workoutSync
            if let record {
                _ = try await service.setCompletedLiftPrivacy(!record.isPrivate, baseline: record, ownerID: ownerID)
            } else {
                _ = try await service.setPublishCompletedLifts(!page.publicByDefault, baseline: page, ownerID: ownerID)
            }
            loading = false
            await load()
        } catch {
            loading = false
            failed = true
        }
    }
}
