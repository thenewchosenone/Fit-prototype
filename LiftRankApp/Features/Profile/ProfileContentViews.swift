import AVFoundation
import Charts
import PhotosUI
import SwiftUI
import UIKit

enum ProfileLiftVideoLibrary {
    static func visibleLifts(
        for profileID: UUID,
        viewerID: UUID,
        allLifts: [LiftSubmission],
        includeLiftsWithoutVideo: Bool = false
    ) -> [LiftSubmission] {
        allLifts
            .filter { lift in
                guard lift.userID == profileID else { return false }
                guard viewerID == profileID || (lift.visibility == .publicLift && !lift.hasUnavailableStatus) else { return false }
                return includeLiftsWithoutVideo || (lift.hasVideoReference &&
                    (viewerID == profileID || lift.resolvedModerationStatus == .clear))
            }
            .sorted { $0.performedAt > $1.performedAt }
    }
}

private extension LiftSubmission {
    var hasVideoReference: Bool {
        !hasUnavailableStatus && (videoAssetID != nil || localVideoURL != nil || remoteVideoURL != nil)
    }
}

struct ProfileLiftVideosSection: View {
    @EnvironmentObject private var appState: AppState
    let profile: UserProfile
    let isCurrentUser: Bool
    let prefilteredLifts: [LiftSubmission]?
    @State private var selectedLift: LiftSubmission?

    init(profile: UserProfile, isCurrentUser: Bool, prefilteredLifts: [LiftSubmission]? = nil) {
        self.profile = profile
        self.isCurrentUser = isCurrentUser
        self.prefilteredLifts = prefilteredLifts
    }

    private var videoLifts: [LiftSubmission] {
        let candidates: [LiftSubmission]
        if let prefilteredLifts {
            candidates = prefilteredLifts.filter(\.hasVideoReference)
        } else {
            candidates = ProfileLiftVideoLibrary.visibleLifts(
            for: profile.id,
            viewerID: appState.currentProfile.id,
            allLifts: appState.lifts
        )
        }
        var bestByExercise: [String: LiftSubmission] = [:]
        for lift in candidates where appState.competitionStore.isSupportedLeaderboardLift(lift)
            && (isCurrentUser || lift.resolvedModerationStatus == .clear) {
            let key = lift.exerciseName.lowercased()
            if bestByExercise[key] == nil || lift.estimatedOneRepMax > bestByExercise[key]!.estimatedOneRepMax {
                bestByExercise[key] = lift
            }
        }
        return bestByExercise.values.sorted {
            MeasurementFormatting.convert($0.weight, from: $0.unit, to: .kilograms) >
            MeasurementFormatting.convert($1.weight, from: $1.unit, to: .kilograms)
        }
    }

    var body: some View {
        let videoLifts = videoLifts
        VStack(alignment: .leading, spacing: 10) {
            CompactSectionHeader(title: "PR videos")
                .id(ProfileSection.prVideos.id)
            if profile.hideLiftVideos && !isCurrentUser {
                LiftEmptyState(
                    title: "PR videos hidden",
                    message: "This lifter keeps submitted videos private.",
                    symbolName: "eye.slash",
                    compact: true
                )
            } else if videoLifts.isEmpty {
                LiftEmptyState(
                    title: "No PR videos yet",
                    message: isCurrentUser
                        ? "Attach a video when you submit a lift. It will appear here when videos are public."
                        : "This athlete has not shared a PR video.",
                    symbolName: "video.badge.plus",
                    actionTitle: isCurrentUser ? "Submit lift with video" : nil,
                    action: isCurrentUser ? { appState.router.sheet = .submitLift } : nil,
                    compact: false
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(videoLifts) { lift in
                        Button {
                            selectedLift = lift
                        } label: {
                            ProfileVideoThumbnail(lift: lift)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("profile.liftVideo.\(lift.id.uuidString)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("profile.prVideos")
            }
        }
        .accessibilityIdentifier("profile.prVideos")
        .sheet(item: $selectedLift) { lift in
            ProfileLiftVideoDetailView(lift: lift)
                .environmentObject(appState)
                .presentationDetents([.large])
        }
    }
}

private struct ProfileVideoThumbnail: View {
    @EnvironmentObject private var appState: AppState
    let lift: LiftSubmission
    @State private var loadedImage: (key: String, proof: LiftSubmission, image: UIImage)?
    @State private var isLoading = true

    private var accessKey: String {
        "\(appState.remotePresentationGeneration).\(appState.competitionStore.playbackAccessGeneration).\(appState.currentProfile.id).\(lift.playbackIdentity).\(appState.canPresentRemoteData)"
    }
    private var image: UIImage? {
        guard let loadedImage, loadedImage.key == accessKey,
              appState.competitionStore.isPlaybackProofCurrent(
                  loadedImage.proof, viewerID: appState.currentProfile.id,
                  generation: appState.competitionStore.playbackAccessGeneration
              ) else { return nil }
        return loadedImage.image
    }

    var body: some View {
        VStack(spacing: 0) {
        ZStack {
            Color.liftSurfaceElevated
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.fill")
                        .font(.title2)
                    Text(isLoading ? "Loading preview…" : "Preview unavailable")
                        .font(.caption2)
                }
                .foregroundStyle(Color.liftMuted)
            }
            if image != nil {
                Color.liftScrim
                Image(systemName: "play.fill")
                    .font(LiftTypography.cardTitle)
                    .foregroundStyle(.white)
                    .shadow(radius: 3)
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .clipped()
            VStack(alignment: .leading, spacing: 2) {
                Text(lift.exerciseName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                Text(MeasurementFormatting.recordedLiftSetText(weight: lift.weight, unit: lift.unit, repetitions: lift.repetitions, includeRepLabel: true))
                    .font(.caption2)
                    .lineLimit(1)
                Text(lift.performedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2).foregroundStyle(Color.liftMuted)
            }
            .foregroundStyle(Color.liftText)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Play \(lift.exerciseName) video, \(MeasurementFormatting.recordedLiftSetText(weight: lift.weight, unit: lift.unit, repetitions: lift.repetitions, includeRepLabel: true)), \(lift.performedAt.formatted(date: .abbreviated, time: .omitted)). \(isLoading ? "Loading preview" : image == nil ? "Preview unavailable" : "Preview available")")
        .task(id: accessKey) {
            let key = accessKey
            loadedImage = nil
            isLoading = true
            defer { if !Task.isCancelled && key == accessKey { isLoading = false } }
            let store = appState.competitionStore
            let viewerID = appState.currentProfile.id
            let generation = store.playbackAccessGeneration
            guard appState.canPresentRemoteData, !appState.isBlocked(lift.userID), !lift.hasUnavailableStatus else { return }
            let proof = appState.isDemoMode ? lift : try? await store.authorizedLiftForPresentation(lift)
            guard key == accessKey, !Task.isCancelled, let proof,
                  let url = await store.playbackURL(for: proof),
                  store.isPlaybackProofCurrent(proof, viewerID: viewerID, generation: generation) else { return }
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 360, height: 360)
            let time = CMTime(seconds: 0, preferredTimescale: 600)
            let thumbnail = try? await generator.image(at: time).image
            guard !Task.isCancelled, key == accessKey, let thumbnail,
                  store.isPlaybackProofCurrent(proof, viewerID: viewerID, generation: generation) else { return }
            loadedImage = (key, proof, UIImage(cgImage: thumbnail))
        }
    }
}

private struct ProfileLiftVideoDetailView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let lift: LiftSubmission
    @State private var playbackURL: URL?
    @State private var authorizedLift: (key: String, lift: LiftSubmission)?
    @State private var isResolvingPlayback = false
    @State private var playbackAttempt = UUID()

    private var accessKey: String {
        "\(appState.remotePresentationGeneration).\(appState.competitionStore.playbackAccessGeneration).\(appState.currentProfile.id).\(lift.playbackIdentity).\(appState.canPresentRemoteData).\(appState.isBlocked(lift.userID)).\(playbackAttempt)"
    }

    private var currentPlaybackURL: URL? {
        guard let authorizedLift, authorizedLift.key == accessKey,
              appState.competitionStore.isPlaybackProofCurrent(
                  authorizedLift.lift, viewerID: appState.currentProfile.id,
                  generation: appState.competitionStore.playbackAccessGeneration
              ) else { return nil }
        return playbackURL
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let authorizedLift, authorizedLift.key == accessKey {
                        let lift = authorizedLift.lift
                        VStack(alignment: .leading, spacing: 5) {
                            Text(lift.exerciseName)
                                .font(.title2.weight(.bold))
                            Text("\(MeasurementFormatting.recordedLiftSetText(weight: lift.weight, unit: lift.unit, repetitions: lift.repetitions)) • \(LiftTimeFormatter.shortDateTime(lift.performedAt))")
                                .font(.subheadline)
                                .foregroundStyle(Color.liftMuted)
                            VerificationBadge(evidenceStatus: lift.resolvedEvidenceStatus)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liftSurface()
                        }

                        if let playbackURL = currentPlaybackURL {
                            ManagedVideoPlayer(url: playbackURL)
                                .frame(height: 320)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .accessibilityIdentifier("profile.liftVideoPlayer")
                        } else if authorizedLift?.key == accessKey, authorizedLift?.lift.hasUnavailableStatus == true {
                            Text("Playback is unavailable until the lift’s status can be checked.")
                                .foregroundStyle(Color.liftMuted)
                        } else if isResolvingPlayback {
                            LiftCard {
                                HStack(spacing: 12) {
                                    ProgressView()
                                    Text("Preparing lift video…")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                        } else {
                            LiftEmptyState(
                                title: "Video unavailable",
                                message: "This lift or video can’t be opened.",
                                symbolName: "video.slash",
                                actionTitle: "Retry",
                                action: { playbackAttempt = UUID() }
                            )
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Lift video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
            .task(id: accessKey) {
                let key = accessKey
                isResolvingPlayback = true
                playbackURL = nil
                authorizedLift = nil
                defer { if !Task.isCancelled && key == accessKey { isResolvingPlayback = false } }
                guard appState.canPresentRemoteData, !appState.isBlocked(lift.userID) else { return }
                let current = appState.isDemoMode ? lift
                    : try? await appState.competitionStore.authorizedLiftForPresentation(lift)
                guard !Task.isCancelled, key == accessKey, let current else { return }
                authorizedLift = (key, current)
                guard !current.hasUnavailableStatus else { return }
                let generation = appState.competitionStore.playbackAccessGeneration
                let viewerID = appState.currentProfile.id
                let url = await appState.competitionStore.playbackURL(for: current)
                guard !Task.isCancelled, key == accessKey,
                      appState.competitionStore.isPlaybackProofCurrent(current, viewerID: viewerID, generation: generation) else { return }
                playbackURL = url
            }
        }
    }

    private func retryPlayback() {
        playbackURL = nil
        isResolvingPlayback = true
        Task {
            playbackURL = await appState.competitionStore.playbackURL(for: lift, forceRefresh: true)
            isResolvingPlayback = false
        }
    }
}

private enum EditProfileSelector: String, Identifiable {
    case location
    case gym

    var id: String { rawValue }
    var title: String { self == .location ? "Choose Location" : "Choose Primary Gym" }
}

private struct EditProfileLocation: Identifiable, Hashable {
    let city: String
    let state: String
    let countryCode: String
    var id: String {
        let region = LaunchLocationCatalog.regionName(state, countryCode: countryCode)
        let cityKey = city.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return "\(countryCode)|\(region.lowercased())|\(cityKey)"
    }

    static let catalog: [EditProfileLocation] = {
        var unique: [String: EditProfileLocation] = [:]
        for country in LaunchLocationCatalog.countries {
            for region in country.regions {
                for city in region.cities {
                    let location = EditProfileLocation(city: city, state: region.name, countryCode: country.code)
                    unique[location.id] = location
                }
            }
        }
        return unique.values.sorted(by: locationSort)
    }()

    static func locationSort(_ lhs: EditProfileLocation, _ rhs: EditProfileLocation) -> Bool {
        lhs.state == rhs.state
            ? lhs.city.localizedCaseInsensitiveCompare(rhs.city) == .orderedAscending
            : lhs.state.localizedCaseInsensitiveCompare(rhs.state) == .orderedAscending
    }
}

struct EditProfileView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft = MockData.emptyProfile
    @State private var originalDraft = MockData.emptyProfile
    @State private var confirmingDiscard = false
    private var hasChanges: Bool { hasLoadedDraft && (draft != originalDraft || updatesPrimaryGym) }
    @State private var showingPhotoManager = false
    @State private var activeSelector: EditProfileSelector?
    @State private var selectedGymID: UUID?
    @State private var updatesPrimaryGym = false
    @State private var showingUsernameChangeConfirmation = false
    @State private var hasLoadedDraft = false
    @State private var selectedBodyweightEntry: BodyweightEditorPresentation?

    private var selectedGym: Gym? {
        appState.gyms.first { $0.id == selectedGymID }
    }

    private var locations: [EditProfileLocation] {
        var unique = Dictionary(uniqueKeysWithValues: EditProfileLocation.catalog.map { ($0.id, $0) })
        for gym in appState.gyms where !gym.city.isEmpty && !gym.state.isEmpty {
            let code = gym.countryCode ?? "US"
            let location = EditProfileLocation(city: gym.city, state: LaunchLocationCatalog.regionName(gym.state, countryCode: code), countryCode: code)
            unique[location.id] = location
        }
        if !draft.city.isEmpty && !draft.state.isEmpty {
            let current = EditProfileLocation(city: draft.city, state: draft.state, countryCode: draft.countryCode ?? "US")
            unique[current.id] = current
        }
        return unique.values.sorted(by: EditProfileLocation.locationSort)
    }

    private var orderedGyms: [Gym] {
        func locationPriority(for gym: Gym) -> Int {
            let country = draft.countryCode ?? "US"
            guard (gym.countryCode ?? "US") == country else { return 3 }
            if LaunchLocationCatalog.matches(gym, countryCode: country, region: draft.state, city: draft.city) { return 0 }
            if LaunchLocationCatalog.matches(gym, countryCode: country, region: draft.state) { return 1 }
            return 2
        }

        return appState.gyms.sorted {
            let leftPriority = locationPriority(for: $0)
            let rightPriority = locationPriority(for: $1)
            if leftPriority != rightPriority { return leftPriority < rightPriority }
            if $0.state.caseInsensitiveCompare($1.state) != .orderedSame {
                return $0.state.localizedCaseInsensitiveCompare($1.state) == .orderedAscending
            }
            if $0.city.caseInsensitiveCompare($1.city) != .orderedSame {
                return $0.city.localizedCaseInsensitiveCompare($1.city) == .orderedAscending
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var profilePhotoDescription: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Profile photo")
                .font(.headline)
            Text("Manage separately")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func profileField<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            LabeledContent(title, content: content)
        }
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                Form {
                    Section("Identity") {
                        Button {
                            showingPhotoManager = true
                        } label: {
                            Group {
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 12) {
                                        ProfileAvatar(profile: draft, size: 76)
                                        profilePhotoDescription
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    HStack(spacing: 14) {
                                        ProfileAvatar(profile: draft, size: 76)
                                        profilePhotoDescription
                                    }
                                }
                            }
                        }
                        profileField("Username") {
                            TextField("Username", text: $draft.username)
                                .textContentType(.none)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .multilineTextAlignment(.trailing)
                        }
                        profileField("Display name") {
                            TextField("Display name", text: $draft.displayName)
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("editProfile.displayName")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Bio")
                            TextField("Tell athletes about your training", text: bioBinding, axis: .vertical)
                                .lineLimit(2...4)
                            Text("Shown on your public profile.")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                        }
                        profileField("Age group") {
                            Text(draft.ageGroup)
                        }
                        profileField("Gender") {
                            Picker("Gender", selection: $draft.sexCategory) {
                                ForEach(SexCategory.allCases) { Text($0.rawValue).tag($0) }
                            }
                            .labelsHidden()
                        }
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Years training")
                                HStack {
                                    Text("\(draft.yearsExperience)")
                                    Spacer()
                                    Stepper("Years training", value: $draft.yearsExperience, in: 0...100)
                                        .labelsHidden()
                                        .fixedSize()
                                }
                            }
                        } else {
                            Stepper("Years training: \(draft.yearsExperience)", value: $draft.yearsExperience, in: 0...100)
                        }
                        Text("Years training is shown on your public profile.")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    Section {
                        DisclosureGroup("Earned status · \(appState.earnedExperienceLevel.rawValue)") {
                            Text(appState.earnedExperienceDescription)
                            Text("Shown as verified experience on your public profile.")
                        }
                        .font(.subheadline)
                    }
                    Section("Body") {
                        if dynamicTypeSize.isAccessibilitySize {
                            profileField("Height") {
                                HStack {
                                    TextField("Height", value: $draft.heightInches, format: .number.precision(.fractionLength(0...1)))
                                        .keyboardType(.decimalPad)
                                        .multilineTextAlignment(.trailing)
                                    Text("in").foregroundStyle(Color.liftMuted)
                                }
                            }
                        } else {
                            NumericInputField(title: "Height", value: $draft.heightInches, unit: "in", presentation: .formRow)
                        }
                        Button {
                            selectedBodyweightEntry = BodyweightEditorPresentation(
                                ownerID: appState.currentProfile.id,
                                entries: appState.bodyweightEntries,
                                currentBodyweightPounds: draft.bodyweightPounds
                            )
                        } label: {
                            let value = MeasurementFormatting.formatRecordedWeight(
                                MeasurementFormatting.convert(draft.bodyweightPounds, from: .pounds, to: draft.preferredUnit),
                                unit: draft.preferredUnit
                            )
                            if dynamicTypeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Log bodyweight")
                                    Text(value)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            } else {
                                LabeledContent("Log bodyweight", value: value)
                            }
                        }
                        .accessibilityIdentifier("editProfile.logBodyweight")
                        Text("Bodyweight entries save separately.")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    if let message = appState.accountMessage {
                        Section { Text(message).foregroundStyle(Color.liftRed) }
                    }
                    Section("Location") {
                        profileSelectionRow(
                            title: "Location",
                            value: draft.city.isEmpty ? "Choose a location" : "\(draft.city), \(draft.state) · \(draft.countryCode ?? "US")",
                            symbol: "mappin.and.ellipse"
                        ) { activeSelector = .location }
                        profileSelectionRow(
                            title: "Primary gym",
                            value: selectedGym?.name ?? "No primary gym",
                            symbol: "building.2.fill"
                        ) { activeSelector = .gym }
                        Text("Location and primary gym appear publicly according to Settings → Privacy.")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Edit Profile")
            .onAppear {
                guard !hasLoadedDraft else { return }
                hasLoadedDraft = true
                draft = appState.currentProfile
                draft.bodyweightPounds = ProfileDataAuthority.latestLoggedBodyweight(
                    profilePounds: draft.bodyweightPounds,
                    entries: appState.bodyweightEntries
                )
                originalDraft = draft
                selectedGymID = appState.gyms.first { $0.id == draft.primaryGymID }?.id
                if selectedGymID == nil, !draft.primaryGymName.isEmpty {
                    let matches = appState.gyms.filter { $0.name == draft.primaryGymName }
                    if matches.count == 1 { selectedGymID = matches.first?.id }
                }
            }
            .sheet(item: $activeSelector) { selector in
                LeaderboardOptionSheet(
                    title: selector.title,
                    options: options(for: selector),
                    selectedID: selectedID(for: selector),
                    isSearchable: true,
                    searchPrompt: selector == .location ? "Search city, region or country" : "Search gym, city, region or country",
                    emptyTitle: selector == .location ? "No locations available" : "No gyms available",
                    emptyMessage: selector == .location
                        ? "Try another city, region or country."
                        : "Try another search, switch to All gyms, or request that this gym be added.",
                    preferredOptionIDs: selector == .gym
                        ? LaunchLocationCatalog.localGymOptionIDs(appState.gyms, profile: draft, noneID: "none") : [],
                    preferredScopeTitle: selector == .gym && !draft.city.isEmpty ? draft.city : nil,
                    allScopeTitle: "All gyms"
                ) { id in
                    select(id, for: selector)
                }
                .presentationDetents([.large])
            }
            .sheet(item: $selectedBodyweightEntry) { entry in
                BodyweightEntryEditor(presentation: entry)
                .environmentObject(appState)
            }
            .onChange(of: appState.currentProfile.bodyweightPounds) { _, weight in
                draft.bodyweightPounds = weight
                originalDraft.bodyweightPounds = weight
            }
            .sheet(isPresented: $showingPhotoManager, onDismiss: {
                draft.avatarPath = appState.currentProfile.avatarPath
                originalDraft.avatarPath = draft.avatarPath
            }) {
                ProfilePhotoManagerView()
                .environmentObject(appState)
            }
            .alert("Change username?", isPresented: $showingUsernameChangeConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Change username and save", role: .destructive) {
                    saveDraft(allowUsernameChange: true)
                }
            } message: {
                Text("Your new username will appear on your profile and submissions.")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmingDiscard = true } else { dismiss() } }
                        .disabled(appState.accountOperationInProgress)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let requested = draft.username
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased()
                        let current = appState.currentProfile.username
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased()
                        if requested != current {
                            showingUsernameChangeConfirmation = true
                        } else {
                            saveDraft(allowUsernameChange: false)
                        }
                    }
                    .disabled(appState.accountOperationInProgress)
                    .accessibilityIdentifier("profile.edit.save")
                }
            }
        }
        .interactiveDismissDisabled(hasChanges || appState.accountOperationInProgress)
        .confirmationDialog("Discard profile changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
    }

    private func saveDraft(allowUsernameChange: Bool) {
        var outgoingDraft = draft
        outgoingDraft.experienceLevel = appState.earnedExperienceLevel
        let privacy = appState.authenticatedPrivacy
        outgoingDraft.hideLiftVideos = !privacy.showLiftVideos
        Task {
            if await appState.saveEditedProfile(
                outgoingDraft,
                primaryGym: selectedGym,
                privacy: privacy,
                allowUsernameChange: allowUsernameChange,
                updatePrimaryGym: updatesPrimaryGym
            ) {
                dismiss()
            }
        }
    }

    private var bioBinding: Binding<String> {
        Binding(
            get: { draft.bio ?? "" },
            set: { draft.bio = $0 }
        )
    }

    private func profileSelectionRow(title: String, value: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(title, systemImage: symbol)
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                        Text(value)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: symbol)
                            .foregroundStyle(Color.liftAccentText)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                            Text(value)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    .frame(minHeight: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value)")
    }

    private func options(for selector: EditProfileSelector) -> [LeaderboardOption] {
        switch selector {
        case .location:
            return locations.map {
                LeaderboardOption(id: $0.id, title: $0.city, subtitle: "\($0.state) · \(LaunchLocationCatalog.countryName($0.countryCode))", symbol: "mappin.and.ellipse")
            }
        case .gym:
            return [LeaderboardOption(id: "none", title: "No primary gym", subtitle: "Keep your memberships", symbol: "building.2")] + orderedGyms.map {
                LeaderboardOption(id: $0.id.uuidString, title: $0.name, subtitle: LaunchLocationCatalog.locationLabel(for: $0), symbol: "building.2.fill")
            }
        }
    }

    private func selectedID(for selector: EditProfileSelector) -> String {
        switch selector {
        case .location:
            return EditProfileLocation(city: draft.city, state: draft.state, countryCode: draft.countryCode ?? "US").id
        case .gym:
            return selectedGymID?.uuidString ?? "none"
        }
    }

    private func select(_ id: String, for selector: EditProfileSelector) {
        switch selector {
        case .location:
            guard let location = locations.first(where: { $0.id == id }) else { return }
            draft.city = location.city
            draft.state = location.state
            draft.countryCode = location.countryCode
            let current = appState.currentProfile
            draft.cityID = current.countryCode == draft.countryCode && current.state == draft.state &&
                current.city == draft.city ? current.cityID : nil
            let localGym = selectedGym.map {
                LaunchLocationCatalog.matches($0, countryCode: location.countryCode, region: location.state, city: location.city)
            } ?? false
            if !draft.primaryGymName.isEmpty && !localGym {
                selectedGymID = nil
                updatesPrimaryGym = true
                draft.primaryGymID = UUID()
                draft.primaryGymName = ""
            }
        case .gym:
            updatesPrimaryGym = true
            if id == "none" {
                selectedGymID = nil
                draft.primaryGymID = UUID()
                draft.primaryGymName = ""
                return
            }
            guard let gymID = UUID(uuidString: id), let gym = appState.gyms.first(where: { $0.id == gymID }) else { return }
            selectedGymID = gym.id
            draft.primaryGymID = gym.id
            draft.primaryGymName = gym.name
        }
    }

}

struct ProfilePhotoManagerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var item: PhotosPickerItem?
    @State private var loading = false
    @State private var saving = false
    @State private var confirmingDiscard = false
    @State private var photoError: String?
    @State private var selectedSourceImage: UIImage?
    @State private var previewImage: UIImage?
    @State private var storedImage: UIImage?
    @State private var showingCropEditor = false
    @State private var showingRemoveConfirmation = false

    private var displayedImage: UIImage? {
        previewImage ??
        LocalProfilePhotoStore.shared.cachedImage(for: appState.currentProfile.avatarPath) ??
        LocalProfilePhotoStore.shared.cachedThumbnail(for: appState.currentProfile.avatarPath) ??
        storedImage
    }

    private var hasExistingOrPendingPhoto: Bool {
        appState.currentProfile.avatarPath != nil || previewImage != nil
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(spacing: 20) {
                        ZStack {
                            Circle()
                                .fill(Color.liftCardRaised)
                                .frame(width: 164, height: 164)

                            if let displayedImage {
                                Image(uiImage: displayedImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 144, height: 144)
                                    .clipShape(Circle())
                            } else {
                                ProfileAvatar(profile: appState.currentProfile, size: 144)
                            }
                        }
                            .padding(.top, 24)

                        if previewImage != nil {
                            LiftCard {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Preview")
                                        .font(LiftTypography.cardTitle)
                                    Text("Use this photo, adjust the crop, or discard your changes.")
                                        .font(.subheadline)
                                        .foregroundStyle(Color.liftMuted)
                                    Button(saving ? "Saving…" : "Use Photo") {
                                        guard let previewImage else { return }
                                        saving = true
                                        photoError = nil
                                        appState.accountMessage = nil
                                        Task { @MainActor in
                                            defer { saving = false }
                                            if await appState.saveProfilePhoto(previewImage) {
                                                storedImage = previewImage
                                                self.previewImage = nil
                                                selectedSourceImage = nil
                                            }
                                        }
                                    }
                                    .buttonStyle(LiftPrimaryButtonStyle())

                                    VStack(spacing: 10) {
                                        Button("Adjust") { showingCropEditor = true }
                                        Button("Discard", role: .destructive) {
                                            previewImage = nil
                                            selectedSourceImage = nil
                                        }
                                    }
                                    .buttonStyle(LiftSecondaryButtonStyle())
                                }
                            }
                        } else if appState.currentProfile.avatarPath != nil {
                            Button("Remove Photo", role: .destructive) {
                                showingRemoveConfirmation = true
                            }
                            .buttonStyle(.bordered)
                        }

                        PhotosPicker(selection: $item, matching: .images) {
                            Label(hasExistingOrPendingPhoto ? "Replace Photo" : "Choose Photo", systemImage: "photo")
                                .font(LiftTypography.cardTitle)
                                .foregroundStyle(Color.liftAccentText)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(LiftSecondaryButtonStyle())

                        if let photoError {
                            Text(photoError)
                                .font(.caption)
                                .foregroundStyle(Color.liftRed)
                        }

                        if loading || saving {
                            ProgressView()
                                .tint(Color.liftAccentText)
                        }
                    }
                    .padding(24)
                }
                .disabled(loading || saving)
            }
            .navigationTitle("Profile Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if previewImage != nil { confirmingDiscard = true } else { dismiss() }
                    }
                    .disabled(loading || saving)
                }
            }
            .interactiveDismissDisabled(previewImage != nil || loading || saving)
            .confirmationDialog("Discard photo changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .confirmationDialog("Remove profile photo?", isPresented: $showingRemoveConfirmation, titleVisibility: .visible) {
                Button("Remove Photo", role: .destructive) {
                    photoError = nil
                    appState.accountMessage = nil
                    appState.removeProfilePhoto()
                }
            } message: {
                Text("This removes your profile photo. You can add a new photo later.")
            }
            .fullScreenCover(isPresented: $showingCropEditor) {
                if let selectedSourceImage {
                    ProfilePhotoCropEditorView(
                        sourceImage: selectedSourceImage,
                        onCancel: {
                            showingCropEditor = false
                        },
                        onCrop: { croppedImage in
                            previewImage = croppedImage
                            showingCropEditor = false
                        }
                    )
                }
            }
            .onChange(of: appState.accountMessage) { _, message in
                if let message { photoError = message }
            }
            .onChange(of: item) { _, newItem in
                guard let newItem else { return }
                loading = true
                photoError = nil
                Task {
                    defer { loading = false }
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self) else {
                            throw LiftRankServiceError.invalidInput("That photo couldn't be read. Choose another image.")
                        }
                        let image = await Task.detached(priority: .userInitiated) {
                            UIImage(data: data)?.preparedForProfileEditing()
                        }.value
                        guard let image else {
                            throw LiftRankServiceError.invalidInput("That photo couldn't be opened. Choose another image.")
                        }
                        selectedSourceImage = image
                        showingCropEditor = true
                        item = nil
                    } catch {
                        photoError = appState.userMessage(error)
                    }
                }
            }
            .task(id: appState.currentProfile.avatarPath) {
                if let fullImage = await LocalProfilePhotoStore.shared.loadImage(for: appState.currentProfile.avatarPath) {
                    storedImage = fullImage
                } else {
                    storedImage = await LocalProfilePhotoStore.shared.loadThumbnail(for: appState.currentProfile.avatarPath)
                }
            }
        }
    }
}

private struct ProfilePhotoCropEditorView: View {
    let sourceImage: UIImage
    let onCancel: () -> Void
    let onCrop: (UIImage) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var zoomScale: CGFloat = 1
    @State private var baseZoomScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
            let cropSide = min(proxy.size.width - 32, proxy.size.height * (isAccessibilitySize ? 0.42 : 0.55))
            let apertureSide = cropSide - 20
            let viewport = CGSize(width: apertureSide, height: apertureSide)
            let actionLayout = isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))

            AppBackground {
                VStack(spacing: isAccessibilitySize ? 12 : 20) {
                    Text("Adjust Photo")
                        .font(.title2.weight(.bold))
                        .padding(.top, 10)

                    Text("Position and scale your photo inside the circle.")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)

                    if !isAccessibilitySize {
                        Spacer(minLength: 0)
                    }

                    ZStack {
                        Color.liftCard
                            .frame(width: cropSide, height: cropSide)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                        Image(uiImage: sourceImage)
                            .resizable()
                            .frame(
                                width: sourceImage.size.width * imageScale(in: viewport),
                                height: sourceImage.size.height * imageScale(in: viewport)
                            )
                            .offset(clampedOffset(in: viewport))
                            .gesture(dragGesture(in: viewport).simultaneously(with: magnificationGesture(in: viewport)))
                            .frame(width: cropSide, height: cropSide)
                            .clipped()

                        Circle()
                            .stroke(Color.white.opacity(0.95), lineWidth: 2)
                            .frame(width: apertureSide, height: apertureSide)

                        Color.black.opacity(0.42)
                            .mask {
                                Rectangle()
                                    .overlay {
                                        Circle()
                                            .frame(width: apertureSide, height: apertureSide)
                                            .blendMode(.destinationOut)
                                    }
                                    .compositingGroup()
                            }
                            .allowsHitTesting(false)
                    }

                    if !isAccessibilitySize {
                        Spacer(minLength: 0)
                    }

                    actionLayout {
                        Button("Cancel") { onCancel() }
                            .buttonStyle(LiftSecondaryButtonStyle())

                        Button("Reset") {
                            zoomScale = 1
                            baseZoomScale = 1
                            offset = .zero
                            baseOffset = .zero
                        }
                        .buttonStyle(LiftSecondaryButtonStyle())

                        Button("Crop") {
                            if let cropped = croppedImage(in: viewport) {
                                onCrop(cropped)
                            } else {
                                onCancel()
                            }
                        }
                        .buttonStyle(LiftPrimaryButtonStyle())
                    }
                    .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func imageScale(in viewport: CGSize) -> CGFloat {
        let base = max(viewport.width / sourceImage.size.width, viewport.height / sourceImage.size.height)
        return base * zoomScale
    }

    private func clampedOffset(in viewport: CGSize) -> CGSize {
        let currentScale = imageScale(in: viewport)
        let renderedWidth = sourceImage.size.width * currentScale
        let renderedHeight = sourceImage.size.height * currentScale
        let maxX = max(0, (renderedWidth - viewport.width) / 2)
        let maxY = max(0, (renderedHeight - viewport.height) / 2)

        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func dragGesture(in viewport: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: baseOffset.width + value.translation.width,
                    height: baseOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                let final = clampedOffset(in: viewport)
                offset = final
                baseOffset = final
            }
    }

    private func magnificationGesture(in viewport: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                zoomScale = min(max(baseZoomScale * value, 1), 4)
            }
            .onEnded { _ in
                zoomScale = min(max(zoomScale, 1), 4)
                baseZoomScale = zoomScale
                let final = clampedOffset(in: viewport)
                offset = final
                baseOffset = final
            }
    }

    private func croppedImage(in viewport: CGSize) -> UIImage? {
        guard let cgImage = sourceImage.cgImage else { return nil }

        let currentScale = imageScale(in: viewport)
        let visibleWidth = viewport.width / currentScale
        let visibleHeight = viewport.height / currentScale
        let clamped = clampedOffset(in: viewport)

        let originX = ((sourceImage.size.width - visibleWidth) / 2) - (clamped.width / currentScale)
        let originY = ((sourceImage.size.height - visibleHeight) / 2) - (clamped.height / currentScale)

        let rect = CGRect(
            x: max(0, min(originX, sourceImage.size.width - visibleWidth)),
            y: max(0, min(originY, sourceImage.size.height - visibleHeight)),
            width: min(visibleWidth, sourceImage.size.width),
            height: min(visibleHeight, sourceImage.size.height)
        ).integral

        guard let cropped = cgImage.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }
}

private extension UIImage {
    /// Produces an upright, one-point-per-pixel editing image so SwiftUI preview
    /// geometry and Core Graphics crop coordinates describe the same pixels.
    func preparedForProfileEditing(maxDimension: CGFloat = 4_096) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }

        let longestSide = max(size.width, size.height)
        let downsampleScale = min(1, maxDimension / longestSide)
        let outputSize = CGSize(
            width: max(1, (size.width * downsampleScale).rounded()),
            height: max(1, (size.height * downsampleScale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: outputSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: outputSize))
        }
    }
}

struct GymDirectoryView: View {
    @EnvironmentObject private var appState: AppState
    @State private var query = ""
    @State private var brand = ""
    @State private var countryCode = ""
    @State private var region = ""
    @State private var isRefreshing = false

    private var matchingGyms: [Gym] {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = cleanQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        let countries = LaunchLocationCatalog.countries
        let countryFilter = countries.first { country in
            country.name.localizedCaseInsensitiveCompare(cleanQuery) == .orderedSame
        }
        let filtered = appState.gyms.filter { gym in
            guard brand.isEmpty || gym.brand == brand,
                  countryCode.isEmpty || (gym.countryCode ?? "US") == countryCode,
                  region.isEmpty || LaunchLocationCatalog.regionName(gym.state, countryCode: gym.countryCode ?? "US") == region,
                  countryFilter == nil || (gym.countryCode ?? "US") == countryFilter?.code else { return false }
            guard !terms.isEmpty else { return true }
            let fields = [gym.name, gym.state, gym.brand ?? "", LaunchLocationCatalog.locationLabel(for: gym)]
            return terms.allSatisfy { term in
                fields.contains { $0.localizedStandardContains(term) }
            }
        }
        return filtered.sorted {
            let leftJoined = appState.isGymJoined($0)
            let rightJoined = appState.isGymJoined($1)
            if leftJoined != rightJoined { return leftJoined }
            if $0.state.caseInsensitiveCompare($1.state) != .orderedSame {
                return $0.state.localizedCaseInsensitiveCompare($1.state) == .orderedAscending
            }
            if $0.city.caseInsensitiveCompare($1.city) != .orderedSame {
                return $0.city.localizedCaseInsensitiveCompare($1.city) == .orderedAscending
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var regions: [String] {
        let names = appState.gyms.compactMap { gym -> String? in
            let code = gym.countryCode ?? "US"
            guard !gym.state.isEmpty, countryCode.isEmpty || code == countryCode else { return nil }
            return LaunchLocationCatalog.regionName(gym.state, countryCode: code)
        }
        return Set(names).sorted()
    }

    private var hasFilters: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !brand.isEmpty || !countryCode.isEmpty || !region.isEmpty }

    var body: some View {
        let matches = matchingGyms
        let joinedMatches = matches.filter(appState.isGymJoined)
        let otherMatches = matches.filter { !appState.isGymJoined($0) }
        let availableCodes = Set(appState.gyms.map { $0.countryCode ?? "US" })
        return AppBackground {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Find your gym")
                            .font(.largeTitle.bold())
                        Text("Your training community. Explore local lifters, public records, and gym rankings.")
                            .foregroundStyle(Color.liftMuted)
                        Label("\(appState.joinedGymCount) of \(AppState.maximumJoinedGyms) gyms joined", systemImage: "building.2")
                            .font(.subheadline)
                            .foregroundStyle(Color.liftAccentText)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(Color.liftMuted)
                        TextField("Search gym, city, region or country", text: $query)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("gyms.search")
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .liftSurface(radius: 12)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            Menu {
                                Picker("Country", selection: $countryCode) {
                                    Text("All countries").tag("")
                                    ForEach(LaunchLocationCatalog.countries.filter { availableCodes.contains($0.code) }.sorted { $0.name < $1.name }) {
                                        Text($0.name).tag($0.code)
                                    }
                                }
                            } label: {
                                Label(countryCode.isEmpty ? "All countries" : LaunchLocationCatalog.countryName(countryCode), systemImage: "globe")
                            }
                            .accessibilityIdentifier("gyms.countryFilter")
                            .onChange(of: countryCode) { _, _ in region = "" }
                            Menu {
                                Picker("Brand", selection: $brand) {
                                    Text("All brands").tag("")
                                    ForEach(Array(Set(appState.gyms.compactMap(\.brand).filter { !$0.isEmpty })).sorted(), id: \.self) { value in
                                        Text(value).tag(value)
                                    }
                                }
                            } label: {
                                Label(brand.isEmpty ? "All brands" : brand, systemImage: "line.3.horizontal.decrease")
                            }
                            .accessibilityIdentifier("gyms.brandFilter")
                            Menu {
                                Picker("State or region", selection: $region) {
                                    Text("All regions").tag("")
                                    ForEach(regions, id: \.self) { value in
                                        Text(value).tag(value)
                                    }
                                }
                            } label: {
                                Label(region.isEmpty ? "All regions" : region, systemImage: "mappin.and.ellipse")
                            }
                            .accessibilityIdentifier("gyms.regionFilter")
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.liftAccentText)

                    HStack {
                        Text("\(matches.count) \(matches.count == 1 ? "gym" : "gyms")")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if hasFilters {
                            Button("Clear filters") { query = ""; brand = ""; countryCode = ""; region = "" }
                                .font(.subheadline)
                                .frame(minHeight: 44)
                        }
                    }

                    if isRefreshing && appState.gyms.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading gyms…")
                                .foregroundStyle(Color.liftMuted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 140)
                    } else if matches.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "building.2.crop.circle")
                                .font(.system(size: 42, weight: .semibold))
                                .foregroundStyle(Color.liftAccentText)
                            Text(!hasFilters
                                 ? (appState.accountMessage == nil ? "No gyms available yet" : "Gym directory unavailable")
                                 : "No matching gyms")
                                .font(.headline)
                            Text(!hasFilters
                                 ? (appState.accountMessage ?? "Refresh the directory or request a gym to be added.")
                                 : "Try another name or location, or clear your filters.")
                                .font(.subheadline)
                                .foregroundStyle(Color.liftMuted)
                                .multilineTextAlignment(.center)
                            if !hasFilters {
                                Button("Refresh gyms") { Task { await refreshGyms() } }
                                    .buttonStyle(.bordered)
                                    .tint(Color.liftAccentText)
                            }
                            Button("Suggest a gym") { appState.showingRequestGym = true }
                                .buttonStyle(.borderedProminent)
                                .tint(Color.liftAccentText)
                                .foregroundStyle(Color.liftBackground)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .liftSurface(radius: 14)
                    } else {
                        if !joinedMatches.isEmpty {
                            gymSection("My gyms", gyms: joinedMatches)
                        }
                        if !otherMatches.isEmpty {
                            gymSection(joinedMatches.isEmpty ? "All gyms" : "More gyms", gyms: otherMatches)
                        }
                    }
                }
                .padding()
            }
            .refreshable { await refreshGyms() }
        }
        .navigationTitle("Gyms")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { appState.showingRequestGym = true } label: {
                    Label("Request gym", systemImage: "plus")
                }
            }
        }
        .task {
            if appState.isAuthenticated {
                await refreshGyms()
            }
        }
    }

    @ViewBuilder
    private func gymSection(_ title: String, gyms: [Gym]) -> some View {
        CompactSectionHeader(title: title)
        LazyVStack(spacing: 0) {
            ForEach(Array(gyms.enumerated()), id: \.element.id) { index, gym in
                NavigationLink {
                    GymDetailView(gym: gym)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: appState.isPrimaryGym(gym) ? "star.fill" : "building.2.fill")
                            .frame(width: 34, height: 34)
                            .foregroundStyle(appState.isPrimaryGym(gym) ? Color.liftGold : Color.liftAccentText)
                            .background(Color.liftSurfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(gym.name)
                                .font(LiftTypography.rowEmphasis)
                                .foregroundStyle(Color.liftText)
                            Text(LaunchLocationCatalog.locationLabel(for: gym))
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                            Text("\(gym.memberCount) members · \(gym.verifiedLiftCount) approved lifts")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                        }
                        Spacer()
                        if appState.isPrimaryGym(gym) {
                            Text("Primary")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.liftGold)
                        } else if appState.isGymJoined(gym) {
                            Text("Joined")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.liftGreen)
                        }
                        Image(systemName: "chevron.right")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftAccentText)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("gyms.row.\(gym.id.uuidString)")
                if index < gyms.count - 1 {
                    Divider().overlay(Color.liftSeparator).padding(.leading, 58)
                }
            }
        }
        .liftSurface(radius: 12)
    }

    private func refreshGyms() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        await appState.refreshRemoteSocialState()
        isRefreshing = false
    }
}

struct GymDetailView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let gym: Gym
    @State private var showingMembershipLimit = false
    @State private var gymLeaderboardEntries: [LeaderboardEntry] = []
    @State private var isLoadingRankings = true
    @State private var rankingsError: String?
    @State private var selectedVideo: LiftSubmission?
    @State private var showingSubmitLift = false
    @State private var gymAccess: (key: String, gym: Gym)?
    @State private var gymRequestID = UUID()
    @State private var gymAccessError = false
    @State private var membershipAvailable = false

    private var gymAccessKey: String {
        "\(appState.remotePresentationGeneration).\(appState.currentProfile.id).\(gym.id).\(appState.canPresentRemoteData)"
    }
    private var hasGymAccess: Bool { appState.isDemoMode || gymAccess?.key == gymAccessKey }
    private var currentGym: Gym { gymAccess?.gym ?? gym }
    private var visibleGymEntries: [LeaderboardEntry] {
        gymLeaderboardEntries.filter { appState.competitionStore.isSupportedLeaderboardLift($0.lift) }
    }

    private var location: String {
        [currentGym.city, currentGym.state].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var joined: Bool {
        appState.isGymJoined(gym)
    }

    private var isPrimaryGym: Bool {
        appState.isPrimaryGym(gym)
    }

    var body: some View {
        AppBackground {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if hasGymAccess {
                        gymSummary
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(["Leaderboard", "Lift videos", "About"], id: \.self) { section in
                                    Button(section) { proxy.scrollTo(section, anchor: .top) }
                                        .frame(minHeight: 44)
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(Color.liftAccentText)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 12) {
                            MetricCard(title: "Members", value: "\(currentGym.memberCount)", subtitle: "Public gym members")
                            MetricCard(title: "Public lifts", value: "\(currentGym.verifiedLiftCount)", subtitle: "Approved, with linked video", tint: .liftGreen)
                        }
                        rankingSection.id("Leaderboard")
                        videoSection.id("Lift videos")
                        aboutSection.id("About")
                        } else if gymAccessError {
                            LiftEmptyState(title: "Gym unavailable", message: "This gym can’t be loaded.",
                                           actionTitle: "Retry", action: { Task { await loadGymLeaderboard() } })
                        } else if appState.canPresentRemoteData {
                            ProgressView("Checking gym access…")
                        }
                    }
                    .padding()
                }
                .refreshable { await loadGymLeaderboard() }
            }
            .navigationTitle("Gym")
            .navigationBarTitleDisplayMode(.inline)
            .alert("Gym limit reached", isPresented: $showingMembershipLimit) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Leave one of your secondary gyms before joining another. Members can belong to a maximum of \(AppState.maximumJoinedGyms) gyms.")
            }
            .task(id: gymAccessKey) { await loadGymLeaderboard() }
            .sheet(item: $selectedVideo) { lift in
                ProfileLiftVideoDetailView(lift: lift).environmentObject(appState)
            }
            .sheet(isPresented: $showingSubmitLift) {
                SubmitLiftView(gymID: gym.id).environmentObject(appState)
            }
        }
    }

    private var gymSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(currentGym.brand ?? "Your training community", systemImage: "building.2.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.liftAccentText)
            Text(currentGym.name).font(.largeTitle.bold())
            Text(location).foregroundStyle(Color.liftMuted)
            Text("A shared place to train. A community to grow with.")
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)
            if appState.isDemoMode || membershipAvailable {
            if isPrimaryGym {
                Label("Primary gym", systemImage: "star.fill")
                    .foregroundStyle(Color.liftAccentText)
            } else if joined {
                Menu {
                    Button("Make primary gym", systemImage: "star") { appState.setPrimaryGym(gym) }
                    Button("Leave gym", role: .destructive) { appState.leaveGym(gym) }
                } label: {
                    Label("Joined · Manage membership", systemImage: "checkmark.circle")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            HStack(spacing: 12) {
                if !joined {
                    PrimaryButton(title: "Join gym", symbolName: "plus.circle") {
                        if !appState.joinGym(gym) { showingMembershipLimit = true }
                    }
                }
                PrimaryButton(title: "Submit a lift", symbolName: "plus") { showingSubmitLift = true }
                    .disabled(!joined)
                    .accessibilityIdentifier("gym.submitLift")
            }
            Text(joined
                 ? "\(appState.joinedGymCount) of \(AppState.maximumJoinedGyms) gyms joined. Public lifts you assign here can appear in this gym’s rankings."
                 : "Join this gym to assign a lift to it. You can join up to \(AppState.maximumJoinedGyms) gyms.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            } else {
                Text("Gym membership couldn’t be checked.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                Button("Retry membership check") { Task { await loadGymLeaderboard() } }
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftSurface(radius: 16)
    }

    private var rankingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "The gym leaderboard")
            Text("Public, video-backed total rankings. The server determines which records are eligible.")
                .font(.subheadline).foregroundStyle(Color.liftMuted)
            if isLoadingRankings {
                ProgressView("Loading gym rankings…").frame(maxWidth: .infinity, minHeight: 80)
            } else if let rankingsError {
                LiftEmptyState(title: "Rankings unavailable", message: rankingsError, symbolName: "wifi.exclamationmark",
                               actionTitle: "Retry", action: { Task { await loadGymLeaderboard() } })
            } else if visibleGymEntries.isEmpty {
                LiftEmptyState(title: "No ranked lifts here yet", message: "Eligible public lifts assigned to this gym will appear here. Membership alone does not create a ranking.", symbolName: "trophy")
            } else {
                ForEach(visibleGymEntries) { entry in
                    Button { appState.selectedProfile = entry.profile } label: {
                        HStack(spacing: 12) {
                            Text("#\(entry.rank)").monospacedDigit().foregroundStyle(Color.liftAccentText)
                            ProfileAvatar(profile: entry.profile, size: 36)
                            Text(entry.profile.displayName.isEmpty ? entry.profile.username : entry.profile.displayName)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(RankingFormatting.leaderboardValueText(for: entry, rankingType: .total, preferredUnit: appState.currentProfile.preferredUnit))
                                .monospacedDigit()
                            Image(systemName: "chevron.right").foregroundStyle(Color.liftMuted)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.liftText)
                        .padding(12)
                        .frame(minHeight: 48)
                        .liftSurface(radius: 12)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button {
                dismiss()
                appState.leaderboardFilters = LeaderboardFilters(exerciseID: nil, rankingType: .total, gymID: gym.id)
                appState.verifiedOnly = true
                appState.selectedTab = 1
            } label: {
                HStack {
                    Label("Explore ranking filters", systemImage: "slider.horizontal.3")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
        }
    }

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "On the gym floor")
            Text("Lift videos from the ranked records shown above.")
                .font(.subheadline).foregroundStyle(Color.liftMuted)
            if isLoadingRankings {
                ProgressView("Loading lift videos…")
            } else if rankingsError != nil {
                Text("Lift videos will appear when the gym rankings can be loaded.")
                    .foregroundStyle(Color.liftMuted)
            } else if visibleGymEntries.filter({ $0.lift.hasVideoReference }).isEmpty {
                LiftEmptyState(title: "No public lift videos yet", message: "Share a public, video-backed lift assigned to this gym to put your work on the board.", symbolName: "play.rectangle")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 12) {
                    ForEach(visibleGymEntries.filter { $0.lift.hasVideoReference }) { entry in
                        Button { selectedVideo = entry.lift } label: {
                            ProfileVideoThumbnail(lift: entry.lift)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "About the gym")
            Label(location, systemImage: "mappin.and.ellipse")
                .foregroundStyle(Color.liftMuted)
            if let query = [currentGym.name, location].joined(separator: " ").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "https://maps.apple.com/?q=\(query)") {
                Link(destination: url) { Label("Find on map", systemImage: "map") }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Text("Video-backed means evidence is attached. Review status and ranking eligibility are separate. Only eligible public records contribute to the local standings.")
                .font(.subheadline).foregroundStyle(Color.liftMuted)
        }
        .padding(16)
        .liftSurface(radius: 16)
    }

    private func loadGymLeaderboard() async {
        let requestID = UUID()
        gymRequestID = requestID
        let accessKey = gymAccessKey
        let viewerID = appState.currentProfile.id
        func requestIsCurrent() -> Bool {
            !Task.isCancelled && gymRequestID == requestID && gymAccessKey == accessKey && appState.canPresentRemoteData
        }
        gymAccess = nil
        membershipAvailable = false
        gymAccessError = false
        gymLeaderboardEntries = []
        selectedVideo = nil
        isLoadingRankings = true
        rankingsError = nil
        guard appState.canPresentRemoteData else { return }
        defer { if requestIsCurrent() { isLoadingRankings = false } }
        if !appState.isDemoMode {
            let service = appState.serviceContainer.gyms
            async let directory = service.gyms(viewerID: viewerID)
            async let memberships = try? service.memberships(viewerID: viewerID)
            do {
                let gyms = try await directory
                let joined = await memberships
                guard requestIsCurrent() else { return }
                guard let freshGym = gyms.first(where: { $0.id == gym.id }) else {
                    gymAccessError = true
                    return
                }
                if let joined {
                    appState.profileStore.replaceGymDirectory(gyms, memberships: joined)
                    membershipAvailable = true
                }
                gymAccess = (accessKey, freshGym)
            } catch {
                guard requestIsCurrent() else { return }
                gymAccessError = true
                return
            }
        }
        do {
            let entries = try await appState.competitionStore.gymLeaderboardEntries(gymID: gym.id)
            guard requestIsCurrent() else { return }
            gymLeaderboardEntries = entries
        } catch {
            guard requestIsCurrent() else { return }
            rankingsError = "Gym rankings couldn’t load. Try again."
        }
    }
}

struct RequestGymView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var city = ""
    @State private var state = ""
    @State private var note = ""

    @State private var confirmingDiscard = false
    private var hasChanges: Bool { !name.isEmpty || !city.isEmpty || !state.isEmpty || !note.isEmpty }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !state.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            AppBackground {
                Form {
                    Section("Gym") {
                        LabeledContent("Gym name") { TextField("Required", text: $name) }
                        LabeledContent("City") { TextField("Required", text: $city) }
                        LabeledContent("State / province") { TextField("Required", text: $state) }
                    }
                    Section("Details · Optional") {
                        TextField("Why should this gym be added?", text: $note, axis: .vertical).lineLimit(3...5)
                    }
                    Section {
                        Text("This request is saved on this device only. It is not sent to Lift Rivals for review.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .scrollContentBackground(.hidden)
            }
                .navigationTitle("Suggest a Gym")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmingDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save on Device") {
                        appState.requestGym(name: name, city: city, state: state, note: note)
                        dismiss()
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("Discard gym request?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard request", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        }
    }
}
