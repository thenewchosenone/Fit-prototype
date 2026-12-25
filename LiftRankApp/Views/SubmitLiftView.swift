import PhotosUI
import SwiftData
import SwiftUI

struct LiftSubmissionPrefill: Identifiable {
    let id: UUID
    let exerciseID: String
    let weight: Double?
    let unit: UnitSystem?
    let repetitions: Int?
    let performedAt: Date?

    init(
        id: UUID = UUID(),
        exerciseID: String,
        weight: Double? = nil,
        unit: UnitSystem? = nil,
        repetitions: Int? = nil,
        performedAt: Date? = nil
    ) {
        self.id = id
        self.exerciseID = exerciseID
        self.weight = weight
        self.unit = unit
        self.repetitions = repetitions
        self.performedAt = performedAt
    }
}

private enum SubmitLiftSelector: String, Identifiable {
    case exercise, gym, equipment, visibility

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exercise: return "Choose Exercise"
        case .gym: return "Choose Gym"
        case .equipment: return "Lifting Gear"
        case .visibility: return "Choose Visibility"
        }
    }
}

struct SubmitLiftView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let prefill: LiftSubmissionPrefill?
    @State private var exercise: Exercise
    @State private var weight: Double?
    @State private var unit: UnitSystem
    @State private var repetitions: Int?
    @State private var isActualOneRepMax: Bool
    @State private var bodyweight = 0.0
    @State private var performedAt: Date
    @State private var gymID: UUID?
    @State private var equipment = EquipmentType.raw
    @State private var caption = ""
    @State private var visibility = LiftVisibility.privateLift
    @State private var confirmsMatchedDumbbells = true
    @State private var pickerItem: PhotosPickerItem?
    @State private var selectedVideoURL: URL?
    @State private var isPreparingVideo = false
    @State private var videoError: String?
    @State private var submissionError: String?
    @State private var gymSelectionError: String?
    @State private var showingVideoReview = false
    @State private var isVideoPickerReady = false
    @State private var showingResult = false
    @State private var submittedLift: LiftSubmission?
    @State private var pendingVideos: [PendingLiftVideo] = []
    @State private var recoveryDraftID: UUID?
    @State private var resumingVideoID: UUID?
    @State private var recoveryError: String?
    @State private var isSubmitting = false
    @State private var initialDraft: [String]?
    @State private var confirmingDiscard = false
    private var draftValues: [String] {
        [exercise.id, String(describing: weight), unit.rawValue, String(describing: repetitions),
         String(isActualOneRepMax), String(bodyweight), String(performedAt.timeIntervalSince1970),
         gymID?.uuidString ?? "", equipment.rawValue, caption, visibility.rawValue,
         String(confirmsMatchedDumbbells), selectedVideoURL?.absoluteString ?? ""]
    }
    private var hasDraftChanges: Bool { initialDraft.map { $0 != draftValues } ?? false }
    @State private var plateLoads: [EditablePlateLoad] = []
    @State private var barbellWeight = 45.0
    @State private var plateLoadingWasEdited = false
    @State private var isSyncingPlateLoading = false
    @State private var isPlateLoadingExpanded = false
    @State private var activeSelector: SubmitLiftSelector?
    @State private var isRefreshingGyms = false

    init(prefill: LiftSubmissionPrefill? = nil, gymID: UUID? = nil) {
        self.prefill = prefill
        let selectedExercise = prefill.flatMap { prefill in
            MockData.exercises.first { $0.id == prefill.exerciseID }
        } ?? MockData.exercises[2]
        _exercise = State(initialValue: selectedExercise)
        _weight = State(initialValue: prefill?.weight)
        _unit = State(initialValue: prefill?.unit ?? .pounds)
        _repetitions = State(initialValue: prefill?.repetitions)
        _isActualOneRepMax = State(initialValue: prefill.map { $0.repetitions == 1 } ?? true)
        _performedAt = State(initialValue: prefill?.performedAt ?? .now)
        _gymID = State(initialValue: gymID)
    }

    private var estimate: Double? {
        guard let weight, weight > 0, let repetitions, repetitions > 0 else { return nil }
        return isActualOneRepMax ? weight : RankingCalculator.epleyOneRepMax(weight: weight, repetitions: repetitions)
    }

    private var bodyweightDisplayValue: Binding<Double> {
        Binding(
            get: {
                MeasurementFormatting.convert(bodyweight, from: .pounds, to: appState.currentProfile.preferredUnit)
            },
            set: { newValue in
                bodyweight = MeasurementFormatting.convert(newValue, from: appState.currentProfile.preferredUnit, to: .pounds)
            }
        )
    }

    private var selectedGym: Gym? {
        appState.gyms.first { $0.id == gymID }
    }

    private var selectedMovement: CompetitiveMovement? { CompetitiveMovement.resolve(exerciseID: exercise.id) }

    var body: some View {
        NavigationStack {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !pendingVideos.isEmpty { pendingVideoCard }
                        liftDetailsCard
                        if dynamicTypeSize.isAccessibilitySize { audienceCard }
                        if !isActualOneRepMax { estimateCard }
                        trainingContextCard
                        videoCard
                        plateCard
                    }
                    .padding(.horizontal, LiftDesign.screenHorizontalPadding)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                submitFooter
            }
            .navigationTitle("Submit Lift")
            .task(id: appState.currentProfile.id) {
                pendingVideos = appState.competitionStore.pendingLiftVideos
                recoveryDraftID = nil
                recoveryError = nil
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasDraftChanges { confirmingDiscard = true } else { dismiss() } }
                        .disabled(isSubmitting || isPreparingVideo || resumingVideoID != nil)
                }
            }
            .sheet(isPresented: $showingResult) {
                if let result = submittedLift {
                    LiftSubmissionResultView(lift: result, hasPendingVideo: pendingVideos.contains { $0.id == result.id }) {
                        showingResult = false
                        submittedLift = nil
                        dismiss()
                    }
                    .environmentObject(appState)
                }
            }
            .sheet(item: $activeSelector) { selector in
                LeaderboardOptionSheet(
                    title: selector.title,
                    options: options(for: selector),
                    selectedID: selectedID(for: selector),
                    isSearchable: selector == .exercise || selector == .gym,
                    searchPrompt: selector == .exercise ? "Search exercises" : "Search gyms",
                    emptyTitle: selector == .gym && isRefreshingGyms ? "Loading gyms" : "No options found",
                    emptyMessage: selector == .gym ? "Your gym directory will appear here." : "Try another search.",
                    preferredOptionIDs: selector == .gym
                        ? LaunchLocationCatalog.localGymOptionIDs(appState.gyms, profile: appState.currentProfile, noneID: "no-gym") : [],
                    preferredScopeTitle: selector == .gym ? appState.currentProfile.city : nil,
                    allScopeTitle: "All gyms",
                    emptyActionTitle: selector == .gym && !isRefreshingGyms ? "Reload gyms" : nil,
                    onEmptyAction: selector == .gym ? { Task { await refreshGymOptions() } } : nil,
                    dismissOnSelection: selector != .gym
                ) { id in
                    if selector == .gym {
                        Task { await selectGym(id) }
                    } else {
                        select(id, for: selector)
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .fullScreenCover(isPresented: $showingVideoReview) {
                VideoReviewView(videoURL: selectedVideoURL) {
                    showingVideoReview = false
                }
            }
            .onChange(of: pickerItem) { _, _ in
                prepareSelectedVideo()
            }
            .alert("Gym unavailable", isPresented: Binding(
                get: { gymSelectionError != nil },
                set: { if !$0 { gymSelectionError = nil } }
            )) {
                Button("OK", role: .cancel) { gymSelectionError = nil }
            } message: {
                Text(gymSelectionError ?? "Choose another gym.")
            }
            .onAppear {
                guard initialDraft == nil else { return }
                bodyweight = appState.currentProfile.bodyweightPounds
                if prefill == nil { unit = appState.currentProfile.preferredUnit }
                selectDefaultGymIfNeeded()
                resetPlateLoadingFromWeight()
                prepareVideoPickerAfterPresentation()
                initialDraft = draftValues
            }
            .task {
                await refreshGymOptions()
            }
            .interactiveDismissDisabled(hasDraftChanges || isSubmitting || isPreparingVideo || resumingVideoID != nil)
            .confirmationDialog("Discard lift draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard draft", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Lift not submitted", isPresented: Binding(
                get: { submissionError != nil },
                set: { if !$0 { submissionError = nil } }
            )) {
                Button("OK", role: .cancel) { submissionError = nil }
            } message: {
                Text(submissionError ?? "Try again.")
            }
            .onChange(of: unit) { oldUnit, newUnit in
                if let weight { self.weight = MeasurementFormatting.convert(weight, from: oldUnit, to: newUnit) }
                resetPlateLoadingFromWeight()
            }
            .onChange(of: weight) { _, _ in
                if !plateLoadingWasEdited {
                    resetPlateLoadingFromWeight()
                }
            }
        }
    }

    private var liftDetailsCard: some View {
        LiftCard(padding: 14, radius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                CompactSectionHeader(title: "Lift details", eyebrow: "Performance")
                LiftActionRow(
                    title: "Exercise",
                    subtitle: exercise.name,
                    symbolName: exerciseSymbol,
                    catalogExercise: MockData.trainingExerciseLibrary.first {
                        $0.rankingExerciseID == exercise.id || $0.id == exercise.id
                    }
                ) {
                    activeSelector = .exercise
                }
                Divider().overlay(Color.liftSeparator)
                Picker("Weight unit", selection: $unit) {
                    ForEach(UnitSystem.allCases) { option in
                        Text(option.rawValue.capitalized).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Weight unit")
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        liftWeightInput
                        repetitionsInput
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        liftWeightInput
                        repetitionsInput
                    }
                }
                if dynamicTypeSize.isAccessibilitySize, let weightOrRepsGuidance {
                    inlineSubmissionGuidance(weightOrRepsGuidance)
                }
                Picker("One-rep max type", selection: $isActualOneRepMax) {
                    Text("Actual 1RM").tag(true)
                    Text("Estimated 1RM").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("One-rep max type")
                if selectedMovement == .dumbbellBenchPress {
                    Toggle("Matched dumbbell pair", isOn: $confirmsMatchedDumbbells)
                        .tint(Color.liftAccentText)
                    Text("Enter the weight of one dumbbell. Both dumbbells must match.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                    if dynamicTypeSize.isAccessibilitySize, let dumbbellGuidance {
                        inlineSubmissionGuidance(dumbbellGuidance)
                    }
                }
                if isActualOneRepMax, let repetitions, repetitions != 1 {
                    Label("An actual 1RM must be exactly one repetition. This set will stay in history but will not rank.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.liftGold)
                }
            }
        }
    }

    private var liftWeightInput: some View {
        OptionalNumericInputField(
            title: selectedMovement == .dumbbellBenchPress ? "Weight per hand" : "Weight",
            value: $weight,
            unit: unit.shortLabel,
            placeholder: "Required",
            presentation: .inset
        )
    }

    private var repetitionsInput: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reps")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftMuted)
            TextField("Required", text: Binding(
                get: { repetitions.map(String.init) ?? "" },
                set: { repetitions = Int($0) }
            ))
            .keyboardType(.numberPad)
            .textFieldStyle(.plain)
            .padding(12)
            .background(Color.liftField)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var trainingContextCard: some View {
        LiftCard(padding: 14, radius: 16) {
            VStack(alignment: .leading, spacing: 10) {
                CompactSectionHeader(title: "Training context")
                VStack(alignment: .leading, spacing: 12) {
                    bodyweightInput
                    DatePicker("Date performed", selection: $performedAt, in: ...Date.now, displayedComponents: .date)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                Divider().overlay(Color.liftSeparator)
                LiftActionRow(title: "Gym", subtitle: selectedGym?.name ?? "No gym", symbolName: "building.2") {
                    activeSelector = .gym
                }
                .accessibilityIdentifier("lift.gym")
                if dynamicTypeSize.isAccessibilitySize, let gymGuidance {
                    inlineSubmissionGuidance(gymGuidance)
                }
                Divider().overlay(Color.liftSeparator)
                LiftActionRow(title: "Lifting gear", subtitle: equipment.rawValue, symbolName: "dumbbell") {
                    activeSelector = .equipment
                }
                Text("Raw means no supportive lifting suit or bench shirt. Equipped means you used that supportive gear.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
        }
    }

    private var estimateCard: some View {
        LiftCard(padding: 12, radius: 16) {
            HStack(spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(LiftTypography.sectionTitle)
                    .foregroundStyle(Color.liftGreen)
                    .frame(width: 34, height: 34)
                    .background(Color.liftGreen.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Estimated one-rep max")
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftTextSecondary)
                    Text(estimate.map { "\(RankingCalculator.format($0)) \(unit.shortLabel)" } ?? "Enter weight and reps to calculate")
                        .font(.system(.title3).weight(.bold))
                    if let weight, let repetitions {
                        Text("Based on \(MeasurementFormatting.recordedLiftSetTextWithX(weight: weight, unit: unit, repetitions: repetitions, includeRepLabel: true))")
                            .font(.caption2)
                            .foregroundStyle(Color.liftTextSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var bodyweightInput: some View {
        NumericInputField(
            title: "Bodyweight",
            value: bodyweightDisplayValue,
            unit: appState.currentProfile.preferredUnit.shortLabel,
            precision: 0...2,
            presentation: .inset
        )
        .frame(maxWidth: .infinity)
    }

    private var plateCard: some View {
        LiftCard(padding: 14, radius: 16) {
            DisclosureGroup(isExpanded: $isPlateLoadingExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Each side")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.liftMuted)
                        Spacer()
                        Button("Recalculate") {
                            plateLoadingWasEdited = false
                            resetPlateLoadingFromWeight()
                        }
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                    }

                    NumericInputField(title: "Barbell", value: $barbellWeight, unit: unit.shortLabel, precision: 0...2, presentation: .inset)
                        .onChange(of: barbellWeight) { _, _ in
                            guard !isSyncingPlateLoading else { return }
                            plateLoadingWasEdited = true
                            updateWeightFromPlateLoading()
                        }

                    ForEach($plateLoads) { $plate in
                        HStack(spacing: 12) {
                            Text(plate.label)
                                .font(.subheadline.weight(.semibold))
                            Text("per side")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                            Spacer()
                            TextField("0", value: $plate.count, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 58)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.liftField)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .onChange(of: plate.count) { _, newValue in
                                    guard !isSyncingPlateLoading else { return }
                                    if newValue < 0 { plate.count = 0 }
                                    plateLoadingWasEdited = true
                                    updateWeightFromPlateLoading()
                                }
                        }
                    }
                }
                .padding(.top, 12)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Plate loading")
                        .font(.headline)
                    Text(weight.map { "Loaded total: \(RankingCalculator.format($0)) \(unit.shortLabel)" } ?? "Enter a weight to calculate plate loading")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
            }
            .tint(Color.liftAccentText)
        }
    }

    private var exerciseSymbol: String {
        MockData.trainingExerciseLibrary.first(where: {
            $0.rankingExerciseID == exercise.id || $0.id == exercise.id
        })?.symbolName
            ?? exercise.symbolName
    }

    private var visibilitySymbol: String {
        switch visibility {
        case .publicLift: return "globe"
        case .friendsLift: return "person.2"
        case .privateLift: return "lock"
        }
    }

    private var submissionConsequence: String {
        switch visibility {
        case .publicLift:
            return "Public lifts appear on your profile."
        case .friendsLift:
            return "Friends-only lifts are visible to accepted friends."
        case .privateLift:
            return "Private lifts are visible only to you."
        }
    }

    private func options(for selector: SubmitLiftSelector) -> [LeaderboardOption] {
        switch selector {
        case .exercise:
            return MockData.exercises.map { exercise in
                let catalogExercise = MockData.trainingExerciseLibrary.first {
                    $0.rankingExerciseID == exercise.id || $0.id == exercise.id
                }
                return LeaderboardOption(
                    id: exercise.id,
                    title: exercise.name,
                    subtitle: exercise.isPowerlift ? "Powerlift" : "Exercise",
                    symbol: catalogExercise?.symbolName ?? exercise.symbolName,
                    exerciseCatalogID: catalogExercise?.id
                )
            }
        case .gym:
            return [LeaderboardOption(
                id: "no-gym",
                title: "No gym",
                subtitle: "Submit without a gym affiliation",
                symbol: "figure.strengthtraining.traditional"
            )] + appState.gyms.map { gym in
                let location = LaunchLocationCatalog.locationLabel(for: gym)
                let membership = appState.isGymJoined(gym) ? "Joined" : "Tap to join"
                return LeaderboardOption(
                    id: gym.id.uuidString,
                    title: gym.name,
                    subtitle: location.isEmpty ? membership : "\(location) • \(membership)",
                    symbol: "building.2"
                )
            }
        case .equipment:
            return EquipmentType.allCases.map {
                LeaderboardOption(
                    id: $0.rawValue,
                    title: $0.rawValue,
                    subtitle: $0 == .raw ? "No supportive lifting suit or bench shirt" : "Supportive lifting suit or bench shirt used",
                    symbol: "dumbbell"
                )
            }
        case .visibility:
            return LiftVisibility.allCases.map { option in
                LeaderboardOption(
                    id: option.rawValue,
                    title: option.rawValue,
                    subtitle: visibilitySubtitle(option),
                    symbol: visibilitySymbol(option)
                )
            }
        }
    }

    private func visibilitySubtitle(_ option: LiftVisibility) -> String {
        switch option {
        case .publicLift: return "Visible on your profile"
        case .friendsLift: return "Visible to accepted friends"
        case .privateLift: return "Visible only to you"
        }
    }

    private func visibilitySymbol(_ option: LiftVisibility) -> String {
        switch option {
        case .publicLift: return "globe"
        case .friendsLift: return "person.2"
        case .privateLift: return "lock"
        }
    }

    private func selectedID(for selector: SubmitLiftSelector) -> String {
        switch selector {
        case .exercise: return exercise.id
        case .gym: return gymID?.uuidString ?? ""
        case .equipment: return equipment.rawValue
        case .visibility: return visibility.rawValue
        }
    }

    private func select(_ id: String, for selector: SubmitLiftSelector) {
        switch selector {
        case .exercise:
            if let option = MockData.exercises.first(where: { $0.id == id }) { exercise = option }
        case .gym:
            break
        case .equipment:
            if let option = EquipmentType.allCases.first(where: { $0.rawValue == id }) { equipment = option }
        case .visibility:
            if let option = LiftVisibility.allCases.first(where: { $0.rawValue == id }) { visibility = option }
        }
    }

    @MainActor
    private func selectGym(_ id: String) async {
        if id == "no-gym" {
            gymID = nil
            activeSelector = nil
            return
        }
        guard let gym = appState.gyms.first(where: { $0.id.uuidString == id }) else { return }
        guard await appState.joinGymForLift(gym) else {
            gymSelectionError = appState.accountMessage ?? "This gym could not be joined. You can join up to three gyms."
            return
        }
        gymID = gym.id
        activeSelector = nil
    }

    @MainActor
    private func refreshGymOptions() async {
        guard appState.isAuthenticated else {
            selectDefaultGymIfNeeded()
            return
        }
        isRefreshingGyms = true
        await appState.refreshRemoteSocialState()
        isRefreshingGyms = false
        selectDefaultGymIfNeeded()
    }

    private func selectDefaultGymIfNeeded() {
        if let selectedGym, appState.isGymJoined(selectedGym) { return }
        gymID = appState.gyms.first(where: {
            $0.id == appState.currentProfile.primaryGymID && appState.isGymJoined($0)
        })?.id ?? appState.gyms.first(where: { appState.isGymJoined($0) })?.id
    }

    private func prepareVideoPickerAfterPresentation() {
        guard !isVideoPickerReady else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            isVideoPickerReady = true
        }
    }

    private func prepareSelectedVideo() {
        guard let pickerItem else { return }
        isPreparingVideo = true
        videoError = nil
        Task {
            do {
                guard let pickedVideo = try await pickerItem.loadTransferable(type: PickedWorkoutVideo.self) else {
                    throw CocoaError(.fileReadUnknown)
                }
                defer { try? FileManager.default.removeItem(at: pickedVideo.temporaryURL) }
                let url = try await appState.persistWorkoutVideo(from: pickedVideo.temporaryURL, fileExtension: pickedVideo.temporaryURL.pathExtension)
                do {
                    _ = try LiftVideoPolicy.validatedFileSize(of: url)
                    try await LiftVideoPolicy.validateDuration(of: url)
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
                await MainActor.run {
                    selectedVideoURL = url
                    appState.uploadProgress = 0
                    isPreparingVideo = false
                    self.pickerItem = nil
                }
            } catch {
                await MainActor.run {
                    selectedVideoURL = nil
                    isPreparingVideo = false
                    videoError = (error as? LiftVideoPolicyError)?.errorDescription
                        ?? "That video could not be prepared. Choose it again."
                    self.pickerItem = nil
                }
            }
        }
    }

    private func resetPlateLoadingFromWeight() {
        isSyncingPlateLoading = true
        defer { isSyncingPlateLoading = false }
        barbellWeight = unit == .pounds ? 45 : 20
        guard let weight else {
            plateLoads = plateOptions.map { EditablePlateLoad(plateWeight: $0, label: "\(RankingCalculator.format($0)) \(unit.shortLabel)", count: 0) }
            return
        }
        var sideWeight = max(0, (weight - barbellWeight) / 2)
        plateLoads = plateOptions.map { plateWeight in
            let count = Int(sideWeight / plateWeight)
            sideWeight -= Double(count) * plateWeight
            return EditablePlateLoad(plateWeight: plateWeight, label: "\(RankingCalculator.format(plateWeight)) \(unit.shortLabel)", count: count)
        }
    }

    private func updateWeightFromPlateLoading() {
        let sideWeight = plateLoads.reduce(0) { total, plate in
            total + (plate.plateWeight * Double(max(0, plate.count)))
        }
        weight = barbellWeight + (sideWeight * 2)
    }

    private var plateOptions: [Double] {
        unit == .pounds ? [45, 35, 25, 10, 5, 2.5] : [25, 20, 15, 10, 5, 2.5, 1.25]
    }

    private var videoCard: some View {
        LiftCard(padding: 14, radius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Video evidence")
                        .font(.headline)
                    Spacer()
                    if selectedVideoURL != nil {
                        VerificationBadge(evidenceStatus: .videoBacked)
                    }
                }
                if selectedVideoURL != nil {
                    Button {
                        showingVideoReview = true
                    } label: {
                        Label("Review selected video", systemImage: "play.rectangle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(LiftCompactProminentButtonStyle())
                    .accessibilityIdentifier("lift.video.review")
                    UploadProgressView()
                    Button(role: .destructive) {
                        Haptics.warning()
                        selectedVideoURL = nil
                    } label: {
                        Label("Remove video", systemImage: "trash")
                    }
                } else {
                    if isVideoPickerReady {
                        PhotosPicker(selection: $pickerItem, matching: .videos) {
                            if isPreparingVideo {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Label("Add video · optional", systemImage: "video.badge.plus")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isPreparingVideo)
                        .accessibilityIdentifier("lift.video.select")
                        .accessibilityHint("Choose a video up to 50 MB and 30 seconds.")
                    } else {
                        Label("Video optional", systemImage: "video")
                            .font(LiftTypography.rowEmphasis)
                            .foregroundStyle(Color.liftMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.liftField)
                        .clipShape(RoundedRectangle(cornerRadius: LiftDesign.controlRadius, style: .continuous))
                    }
                }

                Text("Up to 50 MB and 30 seconds.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                Text("Video-backed means a video is attached. It does not mean the lift has been reviewed.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)

                DisclosureGroup("Recording guidance") {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(["Keep the lifter and plates visible", "Show the complete repetition", "Avoid edited videos", "Show the full range of motion"], id: \.self) { item in
                            Label(item, systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.semibold))
                .tint(Color.liftAccentText)

                Divider().overlay(Color.liftSeparator)

                if !dynamicTypeSize.isAccessibilitySize {
                    LiftActionRow(title: "Visibility", subtitle: visibility.rawValue, symbolName: visibilitySymbol) {
                        activeSelector = .visibility
                    }
                }
                TextField("Add a caption (optional)", text: $caption, axis: .vertical)
                    .lineLimit(2...3)
                    .padding(12)
                    .background(Color.liftField)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if !dynamicTypeSize.isAccessibilitySize { submissionAudienceNote }
                if let videoError {
                    Text(videoError)
                        .font(.caption)
                        .foregroundStyle(Color.liftRed)
                        .accessibilityIdentifier("lift.video.error")
                }
            }
        }
    }

    private var audienceCard: some View {
        LiftCard(padding: 14, radius: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Haptics.light()
                    activeSelector = .visibility
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: visibilitySymbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color.liftAccentText)
                            .frame(width: 34, height: 34)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Audience").font(.body.weight(.semibold))
                            Text(visibility.rawValue).font(.subheadline)
                                .foregroundStyle(Color.liftTextSecondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.liftTextPrimary)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lift.audience")
                submissionAudienceNote
            }
        }
    }

    private var submissionAudienceNote: some View {
        Label(submissionConsequence, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(Color.liftMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func inlineSubmissionGuidance(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(Color.liftMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var submitFooter: some View {
        VStack(spacing: 7) {
            if !dynamicTypeSize.isAccessibilitySize {
                Button { activeSelector = .visibility } label: {
                    Label("Audience: \(visibility.rawValue)", systemImage: visibilitySymbol).font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                }
                if let submissionBlockReason {
                    Text(submissionBlockReason)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.liftMuted)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("lift.submitReason")
                }
            }

            PrimaryButton(
                title: submitButtonTitle,
                symbolName: dynamicTypeSize.isAccessibilitySize ? "" : (isSubmitting ? "hourglass" : "paperplane.fill")
            ) {
                submitLift()
            }
            .accessibilityIdentifier("lift.submit")
            .accessibilityHint(dynamicTypeSize.isAccessibilitySize ? (submissionBlockReason ?? "") : "")
            .disabled(submitDisabled)
        }
        .padding(.horizontal, LiftDesign.screenHorizontalPadding)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Color.liftBackground.opacity(0.98))
        .overlay(alignment: .top) {
            Divider().overlay(Color.liftSeparator)
        }
    }

    private var submitDisabled: Bool {
        submissionBlockReason != nil
    }

    private var submitButtonTitle: String {
        if isSubmitting { return "Submitting..." }
        if dynamicTypeSize.isAccessibilitySize && isPreparingVideo { return "Preparing video..." }
        return "Submit lift"
    }

    private var weightOrRepsGuidance: String? {
        guard let weight, weight > 0, let repetitions, repetitions > 0 else {
            return "Enter the weight and reps for this lift."
        }
        return nil
    }

    private var gymGuidance: String? {
        guard let gymID, !appState.isGymJoined(gymID) else { return nil }
        return "Choose a joined gym or clear the selection."
    }

    private var dumbbellGuidance: String? {
        guard selectedMovement == .dumbbellBenchPress, !confirmsMatchedDumbbells else { return nil }
        return "Confirm that both dumbbells match."
    }

    private var submissionBlockReason: String? {
        if isSubmitting { return "Submitting your lift..." }
        if resumingVideoID != nil { return "Resuming your video upload…" }
        if isPreparingVideo { return "Preparing the selected video..." }
        if recoveryDraftID != nil { return "Resume your pending lift above." }
        return weightOrRepsGuidance ?? gymGuidance ?? dumbbellGuidance
    }

    private var pendingVideoCard: some View {
        LiftCard(padding: 14, radius: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pending proof videos").font(.headline)
                ForEach(pendingVideos) { video in
                    Button {
                        resumeVideo(video.id)
                    } label: {
                        Label(
                            resumingVideoID == video.id
                                ? "Resuming upload…"
                                : "Resume video from \(video.createdAt.formatted(date: .abbreviated, time: .shortened))",
                            systemImage: "arrow.clockwise"
                        )
                        .frame(minHeight: 44)
                    }
                    .disabled(resumingVideoID != nil || isSubmitting || isPreparingVideo)
                }
                if let recoveryError {
                    Text(recoveryError).font(.caption).foregroundStyle(Color.liftRed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func resumeVideo(_ id: UUID) {
        let owner = appState.currentProfile.id
        resumingVideoID = id
        recoveryError = nil
        Task {
            defer { resumingVideoID = nil }
            do {
                let receipt = try await appState.competitionStore.resumeLiftVideo(submissionID: id, canInsertUnconfirmedLift: true)
                guard appState.currentProfile.id == owner else { return }
                pendingVideos = appState.competitionStore.pendingLiftVideos
                submittedLift = receipt
                showingResult = true
            } catch {
                guard appState.currentProfile.id == owner else { return }
                recoveryError = (error as? LiftVideoAttachmentError)?.errorDescription
                    ?? "The video could not be resumed. Try again."
            }
        }
    }

    private func submitLift() {
        guard !submitDisabled, let weight, let repetitions else { return }
        let attemptID = selectedVideoURL.map { _ in UUID() }
        let ownerID = appState.currentProfile.id
        isSubmitting = true
        Task {
            submittedLift = await appState.submitLift(
                exercise: exercise,
                weight: weight,
                unit: unit,
                reps: repetitions,
                isActual: isActualOneRepMax,
                bodyweight: bodyweight,
                date: performedAt,
                gymID: gymID,
                equipment: equipment,
                visibility: visibility,
                videoURL: selectedVideoURL,
                caption: caption,
                requestVerification: selectedVideoURL != nil,
                reservedSubmissionID: attemptID
            )
            isSubmitting = false
            guard appState.currentProfile.id == ownerID else { return }
            pendingVideos = appState.competitionStore.pendingLiftVideos
            if submittedLift != nil {
                showingResult = true
            } else if let attemptID, pendingVideos.contains(where: { $0.id == attemptID }) {
                recoveryDraftID = attemptID
                initialDraft = draftValues
                submissionError = "The lift could not be confirmed. Resume the same attempt under Pending proof videos."
            } else {
                submissionError = appState.accountMessage ?? "The lift could not be submitted."
            }
        }
    }
}

private struct EditablePlateLoad: Identifiable, Hashable {
    let id = UUID()
    var plateWeight: Double
    var label: String
    var count: Int
}

private struct UploadProgressView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if appState.uploadProgress > 0 {
            ProgressView(value: appState.uploadProgress)
                .tint(Color.liftGreen)
        }
    }
}

struct VideoReviewView: View {
    let videoURL: URL?
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let videoURL {
                ManagedVideoPlayer(url: videoURL)
                    .ignoresSafeArea()
            } else {
                Text("No video selected")
            }
            Button {
                close()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white)
                    .padding()
            }
            .accessibilityLabel("Close video review")
        }
    }
}

struct LiftSubmissionResultView: View {
    @EnvironmentObject private var appState: AppState
    let lift: LiftSubmission
    var hasPendingVideo = false
    let done: () -> Void

    var body: some View {
        AppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                Text("Lift submitted")
                    .font(.title.bold())
                    .accessibilityIdentifier("lift.submissionResult")
                Text("Your lift is saved to your submission history. Audience: \(lift.visibility.rawValue).")
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)

                SubmissionSummaryRow(
                    title: "One-rep max",
                    value: MeasurementFormatting.formatBodyweight(lift.estimatedOneRepMax, preferredUnit: appState.currentProfile.preferredUnit),
                    subtitle: lift.isActualOneRepMax ? "Actual one-rep max" : "Estimated one-rep max",
                    symbolName: "chart.line.uptrend.xyaxis",
                    tint: .liftAccentText
                )
                .accessibilityIdentifier("lift.submissionMax")

                SubmissionSummaryRow(
                    title: "Evidence",
                    value: lift.resolvedEvidenceStatus.evidenceMetricValue,
                    subtitle: lift.resolvedEvidenceStatus.evidenceMetricSubtitle,
                    symbolName: lift.resolvedEvidenceStatus.evidenceMetricSymbol,
                    tint: .liftAccentText
                )
                .accessibilityIdentifier("lift.submissionEvidence")

                if hasPendingVideo {
                    Text("To finish uploading this video, reopen Submit Lift and select the pending video.")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                }

                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.liftAccentText)
                    .foregroundStyle(Color.liftBackground)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("lift.submissionDone")
                }
                .padding()
            }
        }
    }
}

private struct SubmissionSummaryRow: View {
    let title: String
    let value: String
    let subtitle: String
    let symbolName: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbolName)
                .font(LiftTypography.cardTitle)
                .foregroundStyle(tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftMuted)
                Text(value)
                    .font(LiftTypography.sectionTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(Color.liftMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liftSurface(radius: 12)
    }
}
