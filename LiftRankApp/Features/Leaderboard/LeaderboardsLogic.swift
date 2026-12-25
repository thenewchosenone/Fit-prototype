import SwiftUI

extension LeaderboardsView {
    var allEntries: [LeaderboardEntry] {
        appState.leaderboardEntries()
    }

    var visibleEntries: [LeaderboardEntry] {
        visibleEntries(from: allEntries)
    }

    func visibleEntries(from entries: [LeaderboardEntry], query: String? = nil) -> [LeaderboardEntry] {
        let query = (query ?? searchText).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            containsLeaderboardSearchTerm(entry.profile.username, query: query) ||
            containsLeaderboardSearchTerm(entry.profile.displayName, query: query) ||
            (!entry.profile.hideGym && containsLeaderboardSearchTerm(entry.profile.primaryGymName, query: query)) ||
            (!entry.profile.hideCity && containsLeaderboardSearchTerm(entry.profile.city, query: query)) ||
            containsLeaderboardSearchTerm(entry.lift.exerciseName, query: query)
        }
    }

    private func containsLeaderboardSearchTerm(_ value: String, query: String) -> Bool {
        value.range(of: query, options: .caseInsensitive) != nil
    }

    var bodyweightClass: WeightClass? {
        RankingCalculator.weightClass(
            for: appState.currentProfile.bodyweightPounds,
            sexCategory: appState.currentProfile.sexCategory,
            classes: WeightClassCatalog.all
        )
    }

    var activeFilterCount: Int {
        var count = 0
        if appState.leaderboardFilters.exerciseID != nil { count += 1 }
        if appState.leaderboardFilters.gymID != nil { count += 1 }
        if appState.leaderboardFilters.city != nil || appState.leaderboardFilters.state != nil || appState.leaderboardFilters.country != nil { count += 1 }
        if appState.leaderboardFilters.sexCategory != nil { count += 1 }
        if appState.leaderboardFilters.ageGroup != nil { count += 1 }
        if appState.leaderboardFilters.weightClassID != nil { count += 1 }
        if appState.isDemoMode && appState.leaderboardFilters.experienceLevel != nil { count += 1 }
        if !appState.verifiedOnly || appState.leaderboardFilters.verificationLevel != nil { count += 1 }
        if appState.isDemoMode && appState.leaderboardFilters.repetitionCount != nil { count += 1 }
        if appState.leaderboardFilters.timeRange != "All time" { count += 1 }
        return count
    }

    var athleteSearchSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("ATHLETES")
                .font(.caption2.weight(.bold))
                .tracking(1)
                .foregroundStyle(Color.liftMuted)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            ForEach(Array(athleteSearchResults.enumerated()), id: \.element.id) { index, profile in
                Button {
                    appState.selectedProfile = profile
                } label: {
                    HStack(spacing: 12) {
                        ProfileAvatar(profile: profile, size: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.displayName)
                                .font(LiftTypography.rowEmphasis)
                                .foregroundStyle(Color.liftText)
                            Text("@\(profile.username)")
                                .font(.caption)
                                .foregroundStyle(Color.liftMuted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftMuted)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("leaderboard.searchAthlete.\(profile.id.uuidString)")
                if index < athleteSearchResults.count - 1 {
                    Divider().overlay(Color.liftSeparator).padding(.leading, 68)
                }
            }
        }
        .liftSurface()
    }

    var rankingTypeBinding: Binding<RankingType> {
        Binding(
            get: { appState.leaderboardFilters.rankingType },
            set: { appState.leaderboardFilters.rankingType = $0 }
        )
    }

    var availableRankingTypes: [RankingType] {
        appState.leaderboardFilters.exerciseID == nil
            ? RankingType.allCases
            : [.absolute, .poundForPound, .mostImproved]
    }

    var valueColumnTitle: String {
        switch appState.leaderboardFilters.rankingType {
        case .absolute: return appState.leaderboardFilters.exerciseID == nil ? "Best" : "PR"
        case .poundForPound: return "P4P"
        case .total: return "Total"
        case .relativeTotal: return "Relative"
        case .mostImproved: return "Improvement"
        }
    }

    var isGlobalScope: Bool {
        appState.leaderboardFilters.gymID == nil &&
        appState.leaderboardFilters.city == nil &&
        appState.leaderboardFilters.state == nil &&
        appState.leaderboardFilters.country == nil &&
        appState.leaderboardFilters.weightClassID == nil
    }

    var filterBar: some View {
        let showsExercise = ![.total, .relativeTotal].contains(appState.leaderboardFilters.rankingType)
        return VStack(spacing: 8) {
            (dynamicTypeSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
             : AnyLayout(HStackLayout(spacing: 8))) {
                scopeFilterControl
            }
            evidenceFilterControl
            if showsExercise {
                (dynamicTypeSize.isAccessibilitySize
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                 : AnyLayout(HStackLayout(spacing: 8))) {
                    exerciseFilterControl
                    if appState.isDemoMode && appState.leaderboardFilters.exerciseID != nil { repetitionsFilterControl }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var scopeFilterControl: some View {
        LeaderboardFilterControl(title: "Compare with", value: scopeLabel, symbol: "globe") {
            activeSelector = .scope
        }
    }

    private var exerciseFilterControl: some View {
        LeaderboardFilterControl(title: "Exercise", value: exerciseLabel, symbol: "dumbbell.fill") {
            activeSelector = .exercise
        }
    }

    private var repetitionsFilterControl: some View {
        LeaderboardFilterControl(title: "Reps", value: repetitionLabel, symbol: "number") {
            activeSelector = .repetitions
        }
    }

    var moreFiltersControl: some View {
        Button {
            Haptics.light()
            appState.showingLeaderboardFilters = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                    .frame(width: 44, height: 44)
                if activeFilterCount > 0 {
                    Text("\(activeFilterCount)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.liftOnAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.liftLime, in: Capsule())
                        .offset(x: -2, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More filters, \(activeFilterCount) active")
        .accessibilityIdentifier("leaderboard.filter.more")
    }

    @ViewBuilder private var evidenceFilterControl: some View {
        if dynamicTypeSize.isAccessibilitySize {
            LeaderboardFilterControl(title: "Lift evidence", value: evidenceTitle(for: selectedOptionID(for: .verification)), symbol: "video") {
                activeSelector = .verification
            }
        } else {
            HStack(spacing: 6) {
                ForEach(["video", "self", "all"], id: \.self) { id in evidenceButton(id, title: evidenceTitle(for: id)) }
            }
            .padding(4)
            .background(Color.liftSurfaceElevated, in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Lift evidence")
        }
    }

    private func evidenceTitle(for id: String) -> String {
        switch id {
        case "video": return "Video-backed"
        case "self": return "Self-reported"
        default: return "All lifts"
        }
    }

    private func evidenceButton(_ id: String, title: String) -> some View {
        let isSelected = selectedOptionID(for: .verification) == id
        return Button {
            apply(id, for: .verification)
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? Color.liftOnAccent : Color.liftMuted)
                .frame(maxWidth: .infinity, minHeight: 38)
                .padding(.horizontal, 6)
                .background(isSelected ? Color.liftLime : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("leaderboard.evidence.\(id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    var activeFilterChips: some View {
        let filters = appState.leaderboardFilters
        if filters.sexCategory != nil || filters.ageGroup != nil || filters.weightClassID != nil || (appState.isDemoMode && filters.experienceLevel != nil) || filters.timeRange != "All time" {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let sex = filters.sexCategory {
                        activeFilterChip(sex.rawValue) {
                            appState.leaderboardFilters.sexCategory = nil
                            appState.leaderboardFilters.weightClassID = nil
                        }
                    }
                    if let ageGroup = filters.ageGroup {
                        activeFilterChip(ageGroup) { appState.leaderboardFilters.ageGroup = nil }
                    }
                    if let weightClassID = filters.weightClassID {
                        let title = WeightClassCatalog.all.first { $0.id == weightClassID }
                            .map { RankingFormatting.weightClassDisplayName($0, preferredUnit: appState.currentProfile.preferredUnit) } ?? "Weight class"
                        activeFilterChip(title) { appState.leaderboardFilters.weightClassID = nil }
                    }
                    if appState.isDemoMode, let experience = filters.experienceLevel {
                        activeFilterChip(experience.rawValue) { appState.leaderboardFilters.experienceLevel = nil }
                    }
                    if filters.timeRange != "All time" {
                        activeFilterChip(filters.timeRange) { appState.leaderboardFilters.timeRange = "All time" }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func activeFilterChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.liftAccentText)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(Color.liftSurfaceElevated, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.liftMuted)
            TextField("Search lifters, gyms, exercises", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    Haptics.light()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.liftMuted)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear leaderboard search")
            }
        }
        .padding(12)
        .liftSurface(radius: LiftDesign.controlRadius)
    }

    var emptyState: some View {
        let hasSearch = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasFilters = activeFilterCount > 0
        return LiftCard {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "list.number")
                    .font(.largeTitle)
                    .foregroundStyle(Color.liftAccentText)
                Text(selfReportedRankScopeMessage == nil ? "No ranked lifters" : "No self-reported lifts")
                    .font(.headline)
                Text(selfReportedRankScopeMessage.map { note in
                    hasSearch ? "No match on this self-reported board. Try another search or broaden the filters. \(note)" : note
                } ?? (hasSearch
                     ? "No ranked lifters match this search. Try another name, gym, city, or exercise."
                     : hasFilters
                        ? "No lifters match \(rankingScopeDescription) with these filters. Broaden or reset them to continue."
                        : leaderboardEvidenceMessage ?? "No eligible lifts have reached this leaderboard yet."))
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)
                (dynamicTypeSize.isAccessibilitySize
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                 : AnyLayout(HStackLayout(spacing: 8))) {
                    if hasSearch {
                        Button("Clear search") {
                            searchText = ""
                            Haptics.light()
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.liftAccentText)
                    }

                    if hasFilters {
                        Button(hasSearch ? "Reset filters & search" : "Reset filters") {
                            resetFilters()
                        }
                        .buttonStyle(LiftCompactProminentButtonStyle())
                    } else if !hasSearch {
                        Button("Submit a lift") {
                            appState.showingSubmitSheet = true
                        }
                        .buttonStyle(LiftCompactProminentButtonStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var leaderboardEvidenceMessage: String? {
        if appState.verifiedOnly {
            return "Eligible public lifts with attached video evidence are ranked here. Video-backed does not mean review-approved."
        }
        if appState.leaderboardFilters.verificationLevel == .selfReported {
            return "Eligible public lifts without video evidence appear here. Adding a video moves a lift to Video-backed."
        }
        return "All eligible lifts combines video-backed and self-reported records, taking your best eligible result per movement. Private records are excluded."
    }

    var selfReportedRankScopeMessage: String? {
        guard !appState.isDemoMode,
              appState.leaderboardFilters.verificationLevel == .selfReported else { return nil }
        return "Ranks are calculated from eligible self-reported lifts for this metric, scope, and time range. This view shows the top 200 self-reported results."
    }

    func resetFilters() {
        appState.leaderboardFilters = LeaderboardFilters(exerciseID: nil)
        appState.verifiedOnly = true
        searchText = ""
        Haptics.light()
    }

    var scopeLabel: String {
        if let gymID = appState.leaderboardFilters.gymID {
            if let gym = appState.gyms.first(where: { $0.id == gymID }) {
                return gym.name
            }
            if gymID == appState.currentProfile.primaryGymID,
               !appState.currentProfile.primaryGymName.isEmpty {
                return appState.currentProfile.primaryGymName
            }
        }
        if let city = appState.leaderboardFilters.city, !city.isEmpty { return city }
        if let state = appState.leaderboardFilters.state, !state.isEmpty { return state }
        if let country = appState.leaderboardFilters.country, !country.isEmpty { return country }
        if let bodyweightClass,
           appState.leaderboardFilters.weightClassID == bodyweightClass.id { return "My weight class" }
        return isGlobalScope ? "Global" : "Custom"
    }

    var exerciseLabel: String {
        guard let id = appState.leaderboardFilters.exerciseID else { return "All exercises" }
        return MockData.exercises.first(where: { $0.id == id })?.name ?? "Selected"
    }

    var rankingScopeDescription: String { "\(scopeLabel) · \(appState.leaderboardFilters.rankingType.rawValue)" }

    var repetitionLabel: String {
        appState.leaderboardFilters.repetitionCount.map { "\($0)" } ?? "All"
    }

    func options(for selector: LeaderboardSelector) -> [LeaderboardOption] {
        switch selector {
        case .scope:
            let broadScopes: [LeaderboardOption] = [
                .init(id: "global", title: "Global", subtitle: "All ranked lifters", symbol: "globe", sectionTitle: "Compare with"),
                .init(id: "city", title: "My city", subtitle: "\(appState.currentProfile.city), \(appState.currentProfile.state)", symbol: "mappin.and.ellipse", sectionTitle: "Compare with"),
                .init(id: "state", title: "My state", subtitle: appState.currentProfile.state, symbol: "map", sectionTitle: "Compare with"),
                .init(id: "country", title: "My country", subtitle: appState.currentProfile.countryCode ?? "", symbol: "globe.americas.fill", sectionTitle: "Compare with"),
                .init(id: "class", title: "My weight class", subtitle: bodyweightClass.map { "Class limit: \(RankingFormatting.weightClassDisplayName($0, preferredUnit: appState.currentProfile.preferredUnit))" }, symbol: "person.crop.rectangle.stack", sectionTitle: "Compare with")
            ]
            let primaryGymID = appState.currentProfile.primaryGymID
            let joinedGymIDs = Set(appState.gyms.filter { appState.isGymJoined($0) }.map(\.id))
            let gymScopes = appState.gyms.sorted { left, right in
                let leftPriority = left.id == primaryGymID ? 0 : joinedGymIDs.contains(left.id) ? 1 : 2
                let rightPriority = right.id == primaryGymID ? 0 : joinedGymIDs.contains(right.id) ? 1 : 2
                if leftPriority != rightPriority { return leftPriority < rightPriority }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }.map { gym in
                let location = LaunchLocationCatalog.locationLabel(for: gym)
                let label = gym.id == primaryGymID ? "Primary gym" : (joinedGymIDs.contains(gym.id) ? "Joined" : nil)
                return LeaderboardOption(
                    id: "gym:\(gym.id.uuidString)",
                    title: gym.name,
                    subtitle: [label, location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    symbol: "building.2",
                    sectionTitle: "Gyms"
                )
            }
            let availableScopes = broadScopes.filter { option in
                switch option.id {
                case "city": !appState.currentProfile.city.isEmpty
                case "state": !appState.currentProfile.state.isEmpty
                case "country": !(appState.currentProfile.countryCode ?? "").isEmpty
                case "class": bodyweightClass != nil
                default: true
                }
            }
            return availableScopes + gymScopes
        case .exercise:
            return [.init(id: "all", title: "All exercises")] + MockData.exercises.map { exercise in
                let catalogExercise = MockData.trainingExerciseLibrary.first {
                    $0.rankingExerciseID == exercise.id || $0.id == exercise.id
                }
                return LeaderboardOption(
                    id: exercise.id,
                    title: exercise.name,
                    subtitle: catalogExercise.map { "\($0.equipment) · \($0.resolvedMuscleProfile.primaryDescription)" }
                )
            }
        case .repetitions:
            return [
                .init(id: "all", title: "All rep counts", symbol: "number"),
                .init(id: "1", title: "1 rep", symbol: "1.circle"),
                .init(id: "3", title: "3 reps", symbol: "3.circle"),
                .init(id: "5", title: "5 reps", symbol: "5.circle"),
                .init(id: "8", title: "8 reps", symbol: "8.circle"),
                .init(id: "10", title: "10 reps", symbol: "10.circle"),
                .init(id: "custom", title: "Custom rep count", symbol: "number.square")
            ]
        case .age:
            return [.init(id: "all", title: "All ages", symbol: "person.2")] +
                LeaderboardAgeGroupPresentation.groups(from: appState.profiles).map {
                .init(id: $0, title: $0, subtitle: LeaderboardAgeGroupPresentation.subtitle(for: $0), symbol: "person")
            }
        case .timeRange:
            return ["All time", "This year", "Last 90 days", "This month", "This week"].map {
                .init(id: $0, title: $0, symbol: "calendar")
            }
        case .verification:
            return [
                .init(id: "video", title: "Video-backed", subtitle: "Only lifts with attached video evidence", symbol: "video.fill"),
                .init(id: "all", title: "All lifts", subtitle: "Video-backed and self-reported", symbol: "tray.full.fill"),
                .init(id: "self", title: "Self-reported", subtitle: "Only lifts without video evidence", symbol: "person.fill")
            ]
        }
    }

    func selectedOptionID(for selector: LeaderboardSelector) -> String {
        switch selector {
        case .scope:
            if let gymID = appState.leaderboardFilters.gymID { return "gym:\(gymID.uuidString)" }
            if let city = appState.leaderboardFilters.city, !city.isEmpty {
                return city == appState.currentProfile.city ? "city" : "custom"
            }
            if let state = appState.leaderboardFilters.state, !state.isEmpty {
                return state == appState.currentProfile.state ? "state" : "custom"
            }
            if let country = appState.leaderboardFilters.country, !country.isEmpty {
                return country == appState.currentProfile.countryCode ? "country" : "custom"
            }
            if let bodyweightClass,
               appState.leaderboardFilters.weightClassID == bodyweightClass.id { return "class" }
            if appState.leaderboardFilters.weightClassID != nil { return "custom" }
            return "global"
        case .exercise: return appState.leaderboardFilters.exerciseID ?? "all"
        case .repetitions: return appState.leaderboardFilters.repetitionCount.map(String.init) ?? "all"
        case .age: return appState.leaderboardFilters.ageGroup ?? "all"
        case .timeRange: return appState.leaderboardFilters.timeRange
        case .verification:
            if let level = appState.leaderboardFilters.verificationLevel {
                return level == .selfReported ? "self" : "video"
            }
            return appState.verifiedOnly ? "video" : "all"
        }
    }

    func apply(_ optionID: String, for selector: LeaderboardSelector) {
        Haptics.light()
        switch selector {
        case .scope:
            appState.leaderboardFilters.gymID = nil
            appState.leaderboardFilters.cityID = nil
            appState.leaderboardFilters.city = nil
            appState.leaderboardFilters.state = nil
            appState.leaderboardFilters.country = nil
            appState.leaderboardFilters.weightClassID = nil
            if optionID == "city" {
                appState.leaderboardFilters.cityID = appState.currentProfile.cityID
                appState.leaderboardFilters.city = appState.currentProfile.city
                appState.leaderboardFilters.state = appState.currentProfile.state
                appState.leaderboardFilters.country = appState.currentProfile.countryCode
            } else if optionID == "state" {
                appState.leaderboardFilters.state = appState.currentProfile.state
                appState.leaderboardFilters.country = appState.currentProfile.countryCode
            } else if optionID == "country" {
                appState.leaderboardFilters.country = appState.currentProfile.countryCode
            } else if optionID == "class" {
                appState.leaderboardFilters.sexCategory = appState.currentProfile.sexCategory
                appState.leaderboardFilters.weightClassID = bodyweightClass?.id
            } else if optionID.hasPrefix("gym:"),
                      let gymID = UUID(uuidString: String(optionID.dropFirst(4))) {
                appState.leaderboardFilters.gymID = gymID
            }
        case .exercise:
            appState.selectLeaderboardExercise(optionID == "all" ? nil : optionID)
        case .repetitions:
            if optionID == "custom" {
                showingCustomRepInput = true
            } else {
                appState.leaderboardFilters.repetitionCount = optionID == "all" ? nil : Int(optionID)
            }
        case .age:
            appState.leaderboardFilters.ageGroup = optionID == "all" ? nil : optionID
        case .timeRange:
            appState.leaderboardFilters.timeRange = optionID
        case .verification:
            appState.leaderboardFilters.verificationLevel = nil
            if optionID == "video" {
                appState.verifiedOnly = true
            } else if optionID == "all" {
                appState.verifiedOnly = false
            } else if optionID == "self" {
                appState.verifiedOnly = false
                appState.leaderboardFilters.verificationLevel = .selfReported
            }
        }
    }

    func focusCurrentUserIfNeeded(using proxy: ScrollViewProxy) {
        guard let requestID = appState.leaderboardFocusRequestID,
              requestID != handledFocusRequestID,
              let userIndex = visibleEntries.firstIndex(where: { $0.profile.id == appState.currentProfile.id }) else {
            return
        }

        handledFocusRequestID = requestID
        // The list is paged in groups of 100. Expand it before scrolling so
        // Jump to my rank also works when the athlete is outside the first page.
        leaderboardPage = max(leaderboardPage, userIndex / 100 + 1)
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                proxy.scrollTo(appState.currentProfile.id, anchor: .center)
            }
        }
    }

}
