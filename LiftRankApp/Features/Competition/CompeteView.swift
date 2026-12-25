import SwiftUI

struct CompeteRoute: Hashable {
    enum Screen: Hashable { case chooser, saved, headToHead, allExercises }
    var screen: Screen = .chooser
    var firstID: UUID?
    var secondID: UUID?
    var excludedID: UUID?
    var settings: SavedComparisonSettings?
    var resolvesSavedBookmark = false
    var activeGroup: LiftComparisonGroup?

    init(screen: Screen = .chooser, firstID: UUID? = nil, secondID: UUID? = nil, excludedID: UUID? = nil,
         settings: SavedComparisonSettings? = nil) {
        self.screen = screen
        self.firstID = firstID
        self.secondID = secondID
        self.excludedID = excludedID
        self.settings = settings
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let isSite = parts.scheme == "https" && parts.host.map { ["liftrivals.com", "www.liftrivals.com"].contains($0) } == true
            && parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "friends"
        let isApp = parts.scheme == "liftrank" && parts.host == "friends" && ["/", ""].contains(parts.path)
        guard isSite || isApp else { return nil }
        let params = Dictionary(grouping: parts.queryItems ?? [], by: \.name)
        let fieldNames = ["first", "compare", "exclude", "view", "saved", "useDates", "compareStart", "compareEnd"]
        guard fieldNames.allSatisfy({ (params[$0]?.count ?? 0) <= 1 }) else { return nil }
        func value(_ name: String) -> String? { params[name]?.first?.value }
        excludedID = value("exclude").flatMap(UUID.init(uuidString:))
        if value("compare") == "choose" {
            screen = .chooser
        } else if let target = value("compare").flatMap(UUID.init(uuidString:)) {
            secondID = target
            firstID = value("first").flatMap(UUID.init(uuidString:))
            guard (value("first") == nil || firstID != nil), firstID != secondID else { return nil }
            screen = value("view") == "rival" || firstID != nil ? .allExercises : .headToHead
            resolvesSavedBookmark = screen == .headToHead && value("saved") == "1"
            if screen == .headToHead && (!resolvesSavedBookmark || value("useDates") == "1")
                && (value("compareStart") != nil || value("compareEnd") != nil || value("useDates") == "1") {
                let start = value("compareStart").flatMap { $0.isEmpty ? nil : $0 }
                let through = value("compareEnd").flatMap { $0.isEmpty ? nil : $0 }
                settings = SavedComparisonSettings(start: start, through: through,
                                                   unit: "lb", metric: "recorded", group: "bench", supporting: "all",
                                                   viewerSlot: "left")
                guard settings?.isValid == true else { return nil }
            }
        } else if value("saved") == "1", value("compare") == nil {
            screen = .saved
        } else {
            return nil
        }
    }
}

struct CompeteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let showsClose: Bool
    @State private var route: CompeteRoute
    @State private var chooser: AthleteSlot?
    @State private var savedLinkError: String?
    @State private var routeOwnerID: UUID?

    private enum AthleteSlot: String, Identifiable {
        case first, second
        var id: String { rawValue }
    }

    init(route: CompeteRoute = .init(), showsClose: Bool = false) {
        self.showsClose = showsClose
        _route = State(initialValue: route)
    }

    private var viewerID: UUID { appState.currentProfile.id }
    private var firstID: UUID { route.firstID ?? viewerID }
    private var secondID: UUID? { route.secondID }
    private var includesViewer: Bool { firstID == viewerID || secondID == viewerID }
    private var savedLinkIdentity: String? {
        guard route.resolvesSavedBookmark, appState.canPresentRemoteData else { return nil }
        return "\(appState.remotePresentationGeneration)|\(viewerID)|\(secondID?.uuidString ?? "")"
    }

    var body: some View {
        Group {
            if !appState.isAuthenticated && !appState.isDemoMode {
                AppBackground {
                    LiftEmptyState(title: "Sign in to compare", message: "Choose an athlete and compare shared lifts after you sign in.",
                                   actionTitle: "Sign in", action: { appState.router.cover = .authentication })
                        .padding()
                }
            } else if !appState.canPresentRemoteData {
                AppBackground {
                    LiftEmptyState(title: "Checking account access", message: "Verify your connection to load shared lifts.",
                                   actionTitle: "Retry", action: { Task { await appState.verifyRemotePresentation() } })
                        .padding()
                }
            } else if route.resolvesSavedBookmark {
                AppBackground {
                    if let savedLinkError {
                        LiftEmptyState(title: "Saved comparison unavailable", message: savedLinkError,
                                       actionTitle: "Saved comparisons", action: { route = .init(screen: .saved) })
                            .padding()
                    } else {
                        ProgressView("Loading saved comparison…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                switch route.screen {
                case .chooser:
                    CompeteChooser(excludedID: route.excludedID, showsEntryLinks: true) { id, screen in
                        route = .init(screen: screen, secondID: id, excludedID: route.excludedID)
                    } showSaved: {
                        route.screen = .saved
                    } showRankings: {
                        dismiss()
                        appState.router.selectedTab = .leaderboards
                    }
                case .saved:
                    SavedCompeteView { id, settings in
                        showSavedMatchup(id, settings: settings)
                    }
                case .headToHead, .allExercises:
                    workspace
                }
            }
        }
        .navigationTitle(route.screen == .saved ? "Saved comparisons" : "Compete")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if route.screen != .chooser {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Choose athletes", systemImage: "person.2") {
                        route = .init(excludedID: route.excludedID)
                    }
                    .labelStyle(.iconOnly)
                }
            }
            if showsClose {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
        }
        .sheet(item: $chooser) { slot in
            NavigationStack {
                CompeteChooser(excludedID: slot == .first ? secondID : firstID, allowsViewer: true) { id, _ in
                    if slot == .first { route.firstID = id }
                    else { route.secondID = id }
                    route.settings = nil
                    route.activeGroup = nil
                    chooser = nil
                }
                .navigationTitle(slot == .first ? "First athlete" : "Second athlete")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { chooser = nil } }
                }
            }
        }
        .onChange(of: viewerID) {
            chooser = nil
            if let routeOwnerID, routeOwnerID != viewerID { route = .init() }
        }
        .onChange(of: appState.canPresentRemoteData, initial: true) {
            if appState.canPresentRemoteData { routeOwnerID = viewerID }
        }
        .task(id: savedLinkIdentity) {
            await resolveSavedLink()
        }
    }

    private func showSavedMatchup(_ id: UUID, settings: SavedComparisonSettings) {
        let viewerIsFirst = settings.viewerSlot != "right"
        route = .init(screen: .headToHead, firstID: viewerIsFirst ? viewerID : id,
                      secondID: viewerIsFirst ? id : viewerID, settings: settings)
    }

    private func resolveSavedLink() async {
        guard let request = savedLinkIdentity, let target = secondID else { return }
        guard target != viewerID else {
            savedLinkError = "Choose a matchup with another athlete."
            return
        }
        let owner = viewerID
        let dateOverride = route.settings
        savedLinkError = nil
        do {
            let state = try await appState.serviceContainer.lifts.savedComparison(viewerID: owner, targetID: target)
            guard request == savedLinkIdentity, !Task.isCancelled else { return }
            guard var settings = state.bookmark?.settings else {
                savedLinkError = "This saved matchup is no longer available."
                return
            }
            if let dateOverride {
                settings.start = dateOverride.start
                settings.through = dateOverride.through
            }
            showSavedMatchup(target, settings: settings)
        } catch {
            guard request == savedLinkIdentity, !Task.isCancelled else { return }
            savedLinkError = "Couldn’t read this saved matchup. Check your saved comparisons."
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { workspaceLinks.fixedSize(horizontal: true, vertical: false) }
                VStack(alignment: .leading, spacing: 0) { workspaceLinks }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.liftBackground)
            .overlay(alignment: .bottom) { Divider().overlay(Color.liftOverlay) }
            if route.screen == .headToHead, let secondID, includesViewer, firstID != secondID {
                let target = firstID == viewerID ? secondID : firstID
                RivalLiftComparisonView(profileID: target, settings: route.settings, group: route.activeGroup,
                                        viewerIsFirst: firstID == viewerID) {
                    chooser = firstID == viewerID ? .second : .first
                } remember: { settings, group in
                    route.settings = settings
                    route.activeGroup = group
                }
                .id(target)
            } else if route.screen == .headToHead {
                AppBackground {
                    LiftEmptyState(title: "Choose a matchup with you", message: "Head-to-head compares your lifts with one other athlete.",
                                   actionTitle: "All exercises", action: { route.screen = .allExercises })
                        .padding()
                }
            } else {
                AllExercisesCompeteView(firstID: firstID, secondID: secondID) { first in
                    chooser = first ? .first : .second
                }
                .id(route)
            }
        }
    }

    @ViewBuilder private var workspaceLinks: some View {
        workspaceButton("Head-to-head", for: .headToHead)
        workspaceButton("All exercises", for: .allExercises)
        workspaceButton("Saved", for: .saved)
    }

    private func workspaceButton(_ title: String, for screen: CompeteRoute.Screen) -> some View {
        let selected = route.screen == screen
        return Button {
            route.screen = screen
        } label: {
            VStack(spacing: 0) {
                Text(title)
                    .font(.subheadline.weight(selected ? .bold : .medium))
                    .foregroundStyle(selected ? Color.liftAccentText : Color.liftTextSecondary)
                    .frame(minHeight: 42)
                Rectangle()
                    .fill(selected ? Color.liftControlTint : Color.clear)
                    .frame(height: 2)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct CompeteChooser: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var query = ""
    @State private var snapshot: Snapshot?
    @State private var requestID = UUID()
    let excludedID: UUID?
    var showsEntryLinks = false
    var allowsViewer = false
    let choose: (UUID, CompeteRoute.Screen) -> Void
    var showSaved: () -> Void = {}
    var showRankings: () -> Void = {}

    private struct Snapshot {
        let identity: String
        let choices: [CompeteAthlete]
        let nearby: [CompeteStanding]
        let boardFailed: Bool
        let error: String?
    }

    private var viewerID: UUID { appState.currentProfile.id }
    private var cleanQuery: String { String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }
    private var identity: String { "\(appState.remotePresentationGeneration)|\(viewerID)|\(excludedID?.uuidString ?? "")|\(cleanQuery)" }
    private var current: Snapshot? { snapshot?.identity == identity && appState.canPresentRemoteData ? snapshot : nil }

    var body: some View {
        List {
            if showsEntryLinks {
                Section {
                    Button(action: showSaved) {
                        HStack(spacing: 10) {
                            Label("Saved comparisons", systemImage: "bookmark")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.liftAccentText)
                    .listRowBackground(Color.liftCard)
                    .accessibilityIdentifier("compete.saved")
                }
            }
            if let current {
                if let error = current.error {
                    Section {
                        LiftEmptyState(title: "Athletes unavailable", message: error, actionTitle: "Retry",
                                       action: { Task { await load() } })
                    }
                } else {
                    if allowsViewer && excludedID != viewerID && cleanQuery.isEmpty {
                        Button("You") { choose(viewerID, .allExercises) }.frame(minHeight: 44)
                    }
                    if showsEntryLinks && cleanQuery.isEmpty { aroundYou(current) }
                    Section {
                        if current.choices.isEmpty {
                            Text(cleanQuery.isEmpty ? "No accepted friends yet. Search by name or username." : "No athletes found.")
                                .foregroundStyle(Color.liftMuted)
                        }
                        ForEach(current.choices) { athlete in
                            Button {
                                choose(athlete.id, .headToHead)
                            } label: {
                                athleteLabel(athlete)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Compare with \(athlete.name)")
                            .accessibilityIdentifier("compete.athlete.\(athlete.id.uuidString)")
                            .listRowBackground(Color.liftCard)
                        }
                        if showsEntryLinks && cleanQuery.isEmpty {
                            NavigationLink("Manage friends") { FriendRequestsView(showRequests: false) }.frame(minHeight: 44)
                        }
                    } header: {
                        Text(cleanQuery.isEmpty ? "Friends" : "Search results")
                            .font(.headline)
                            .foregroundStyle(Color.liftText)
                            .textCase(nil)
                    }
                }
            } else {
                ProgressView("Loading athletes…")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.liftBackground)
        .foregroundStyle(Color.liftText)
        .tint(Color.liftAccentText)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or username")
        .onChange(of: query) {
            if query.count > 100 { query = String(query.prefix(100)) }
        }
        .task(id: identity) {
            if !cleanQuery.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            await load()
        }
        .refreshable { await load() }
    }

    private func athleteLabel(_ athlete: CompeteAthlete) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(athlete.name).font(.headline)
                if let handle = athlete.handle, !handle.isEmpty {
                    Text(handle.hasPrefix("@") ? handle : "@\(handle)").font(.subheadline).foregroundStyle(Color.liftMuted)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").accessibilityHidden(true).foregroundStyle(Color.liftMuted)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func aroundYou(_ state: Snapshot) -> some View {
        Section {
            if let viewer = state.nearby.first(where: { $0.id == viewerID }) {
                ForEach(state.nearby) { row in
                    if row.id == viewerID {
                        standingLabel(row, viewer: viewer)
                            .listRowBackground(Color.liftAccentText.opacity(0.09).background(Color.liftCard))
                            .accessibilityIdentifier("compete.nearby.you")
                    } else {
                        Button { choose(row.id, .allExercises) } label: { standingLabel(row, viewer: viewer) }
                            .buttonStyle(.plain).accessibilityHint("Opens All exercises")
                            .accessibilityIdentifier("compete.nearby.\(row.id.uuidString)")
                            .listRowBackground(Color.liftCard)
                    }
                }
            } else {
                Text(state.boardFailed ? "Rankings are temporarily unavailable. You can still search for an athlete."
                     : "You’re unranked on the verified total board. Browse Rankings to find an athlete.")
                    .foregroundStyle(Color.liftMuted)
            }
            Button(action: showRankings) {
                Label("View Rankings", systemImage: "arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .listRowBackground(Color.liftCard)
        } header: {
            Text("Around you")
                .font(.headline)
                .foregroundStyle(Color.liftText)
                .textCase(nil)
        } footer: {
            Text("Verified total · Squat, bench and deadlift")
                .foregroundStyle(Color.liftTextSecondary)
        }
    }

    private func standingLabel(_ row: CompeteStanding, viewer: CompeteStanding) -> some View {
        let unit = appState.currentProfile.preferredUnit
        let myself = viewerID == row.id
        let weight = MeasurementFormatting.formatDisplayedWeight(row.totalKilograms, unit: unit) {
            $0.formatted(.number.precision(.fractionLength(0...1)))
        }
        let detail = myself ? "You" : row.gapText(from: viewer, unit: unit)
        return (textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))) {
            VStack(alignment: .leading, spacing: 4) {
                Text("#\(row.rank)  \(row.name)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(myself ? Color.liftAccentText : Color.liftText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.caption).foregroundStyle(Color.liftTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                Text(weight)
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(myself ? Color.liftAccentText : Color.liftText)
                    .fixedSize(horizontal: !textSize.isAccessibilitySize, vertical: true)
                if !myself {
                    Label("Compare", systemImage: "arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.liftAccentText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rank \(row.rank), \(row.name), \(weight), \(detail)\(myself ? "" : ", Compare")")
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled, appState.canPresentRemoteData else { return }
        let requestIdentity = identity
        let request = UUID()
        requestID = request
        let owner = viewerID
        let search = cleanQuery
        snapshot = nil
        let services = appState.serviceContainer!
        async let permissions: [UserBlockRecord] = services.social.blocks(viewerID: owner)
        do {
            let blocked = try await permissions
            try Task.checkCancellation()
            var excluded = Set(blocked.map(\.blockedID))
            if let excludedID { excluded.insert(excludedID) }
            var choices: [CompeteAthlete]
            var standings: [CompeteStanding] = []
            var boardFailed = false
            if search.isEmpty {
                async let board: [CompeteStanding]? = showsEntryLinks ? (try? await services.leaderboards.verifiedTotalStandings(viewerID: owner)) : []
                let friends = try await services.social.friendRequests(viewerID: owner)
                choices = friends.filter(\.isAccepted).map { .init(id: $0.userID, name: $0.displayName) }
                let loadedBoard = await board
                boardFailed = loadedBoard == nil
                standings = CompeteStanding.nearby(in: loadedBoard ?? [], viewerID: owner, excluding: excluded)
            } else {
                let results = try await services.social.searchProfiles(query: search, limit: 30, viewerID: owner)
                choices = results.map { .init(id: $0.id, name: $0.displayName, handle: $0.username) }
            }
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            excluded.insert(owner)
            snapshot = .init(identity: requestIdentity, choices: CompeteAthlete.choices(choices, excluding: excluded),
                             nearby: standings, boardFailed: boardFailed, error: nil)
        } catch {
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            snapshot = .init(identity: requestIdentity, choices: [], nearby: [], boardFailed: false,
                             error: "Couldn’t confirm which athletes are available. Try again.")
        }
    }
}

private struct AllExercisesCompeteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var widthClass
    let firstID: UUID
    let secondID: UUID?
    let choose: (Bool) -> Void
    @State private var snapshot: Snapshot?
    @State private var error: String?
    @State private var isEstimated = false
    @State private var unitOverride: UnitSystem?
    @State private var search = ""
    @State private var scope: Scope = .all
    @State private var muscleFilters: Set<MuscleGroup> = []
    @State private var pageSize = 20
    @State private var requestID = UUID()

    private struct Snapshot {
        let identity: String
        let firstName: String
        let secondName: String
        let recorded: [RivalComparisonExercise]
        let estimated: [RivalComparisonExercise]
    }

    private enum Scope: String, CaseIterable, Identifiable {
        case all = "All exercises", bigLifts = "Big lifts", muscles = "Muscle groups"
        var id: Self { self }
    }

    private enum MuscleGroup: String, CaseIterable {
        case chest = "Chest", back = "Back", shoulders = "Shoulders", arms = "Arms", quads = "Quads"
        case posterior = "Glutes & hamstrings", calves = "Calves", core = "Core", other = "Other"

        init(_ muscle: ExerciseMuscleRegion) {
            switch muscle {
            case .upperChest, .chest, .lowerChest: self = .chest
            case .lats, .upperBack, .spinalErectors, .traps: self = .back
            case .frontDelts, .sideDelts, .rearDelts: self = .shoulders
            case .biceps, .triceps, .forearms: self = .arms
            case .quads, .adductors: self = .quads
            case .glutes, .hamstrings: self = .posterior
            case .calves, .tibialis: self = .calves
            case .abs, .obliques: self = .core
            case .neck, .fullBody: self = .other
            }
        }
    }

    private enum MetricFamily: CaseIterable {
        case weight, reps, time, unmatched

        init(_ row: RivalComparisonExercise) {
            guard row.compatible, let record = row.first else {
                self = .unmatched
                return
            }
            if record.kind == .weightReps { self = .weight }
            else { self = record.kind.isTimed ? .time : .reps }
        }
    }

    private var identity: String { "\(appState.remotePresentationGeneration)|\(appState.currentProfile.id)|\(firstID)|\(secondID?.uuidString ?? "")" }
    private var current: Snapshot? { snapshot?.identity == identity && appState.canPresentRemoteData ? snapshot : nil }
    private var unit: UnitSystem { unitOverride ?? appState.currentProfile.preferredUnit }

    var body: some View {
        let catalog = appState.trainingExerciseLibrary.reduce(into: [String: TrainingExerciseCatalogItem]()) { result, item in
            let key = RivalLiftComparison.exerciseKey(item.id).replacingOccurrences(of: "-", with: "_")
            result[key] = item
        }
        let rows = current.map { isEstimated ? $0.estimated : $0.recorded } ?? []
        let searchTerm = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let bigLifts = Set(["barbell_bench_press", "back_squat", "conventional_deadlift", "sumo_deadlift"])
        let searched = rows.filter { searchTerm.isEmpty || $0.name.localizedCaseInsensitiveContains(searchTerm) }
        let groups = searched.reduce(into: [String: Set<MuscleGroup>]()) { result, row in
            let primary = catalog[row.id]?.resolvedMuscleProfile.primary.map(MuscleGroup.init) ?? []
            result[row.id] = primary.isEmpty ? [.other] : Set(primary)
        }
        let visible = searched.filter { row in
            switch scope {
            case .all: true
            case .bigLifts: bigLifts.contains(row.id)
            case .muscles: muscleFilters.isEmpty || groups[row.id]?.isDisjoint(with: muscleFilters) == false
            }
        }
        let matched = visible.filter(\.compatible)
        let firstWins = matched.filter { $0.winner == 0 }.count
        let secondWins = matched.filter { $0.winner == 1 }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LiftCard {
                    VStack(alignment: .leading, spacing: 12) {
                        (widthClass == .compact || textSize.isAccessibilitySize
                         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                         : AnyLayout(HStackLayout(alignment: .top, spacing: 16))) {
                            selector("First athlete", name: current?.firstName, wins: firstWins, first: true)
                            selector("Second athlete", name: current?.secondName, wins: secondWins, first: false)
                        }
                        if let current, firstWins + secondWins > 0 {
                            Divider()
                            winSplit(firstWins: firstWins, secondWins: secondWins, matchup: current)
                        }
                    }
                }
                if let error {
                    LiftEmptyState(title: "Comparison unavailable", message: error,
                                   actionTitle: "Retry", action: { Task { await load() } })
                } else if secondID == nil || firstID == secondID {
                    LiftEmptyState(title: "Choose two athletes", message: "Select a different athlete for each side.", symbolName: "person.2")
                } else if let current {
                    exerciseControls(total: visible.count, matched: matched.count,
                                     tied: matched.count - firstWins - secondWins)
                    if scope == .muscles {
                        muscleOptions(counts: groups.values.reduce(into: [:]) { counts, muscles in
                            for muscle in muscles { counts[muscle, default: 0] += 1 }
                        })
                    }
                    if rows.isEmpty {
                        LiftEmptyState(title: "No shared exercises", message: "There are no available exercise records for this matchup.")
                    } else if visible.isEmpty {
                        Text("No exercises match these filters.").foregroundStyle(Color.liftTextSecondary)
                    } else {
                        exerciseSections(visible, catalog: catalog, matchup: current)
                    }
                    if pageSize < visible.count {
                        Button("Show more exercises") { pageSize += 20 }.frame(minHeight: 44)
                    }
                    DisclosureGroup("How comparisons work") {
                        Text("Wins use the best values from the most recent setup both athletes recorded. Bars share a scale for each metric. Ties earn no wins. Estimated 1RM uses sets of 1–10 reps.")
                            .font(.subheadline).foregroundStyle(Color.liftMuted)
                    }
                    .frame(minHeight: 44)
                } else {
                    ProgressView("Loading shared exercises…").frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
        .background(Color.liftBackground)
        .tint(Color.liftAccentText)
        .onChange(of: search) { pageSize = 20 }
        .onChange(of: scope) { pageSize = 20 }
        .onChange(of: muscleFilters) { pageSize = 20 }
        .onChange(of: isEstimated) { pageSize = 20 }
        .task(id: identity) { await load() }
        .refreshable { await load() }
    }

    private func exerciseControls(total: Int, matched: Int, tied: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exercises").font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("\(total) \(total == 1 ? "exercise" : "exercises") · \(matched) matched · \(tied) tied")
                .font(.subheadline)
                .foregroundStyle(Color.liftTextSecondary)
                .accessibilityIdentifier("compete.exercises.counts")
            (textSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
             : AnyLayout(HStackLayout(spacing: 16))) {
                Menu {
                    Picker("Comparison metric", selection: $isEstimated) {
                        Text("Recorded set").tag(false)
                        Text("Estimated 1RM").tag(true)
                    }
                    Picker("Units", selection: Binding(get: { unit }, set: { unitOverride = $0 })) {
                        Text("lb").tag(UnitSystem.pounds)
                        Text("kg").tag(UnitSystem.kilograms)
                    }
                } label: {
                    Label("\(isEstimated ? "Estimated 1RM" : "Recorded set") · \(unit.shortLabel)", systemImage: "line.3.horizontal.decrease")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("compete.exercises.options")
                Picker("Exercise view", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(minHeight: 44)
                .accessibilityIdentifier("compete.exercises.scope")
            }
            .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.liftTextSecondary)
                    .accessibilityHidden(true)
                TextField("Find an exercise", text: $search,
                          prompt: Text("Find an exercise").foregroundColor(.liftTextSecondary))
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .liftSurface(raised: true)
        }
    }

    private func muscleOptions(counts: [MuscleGroup: Int]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !muscleFilters.isEmpty {
                Button("Clear muscle filters") { muscleFilters.removeAll() }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) { muscleButtons(counts: counts) }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { muscleButtons(counts: counts) }
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Muscle groups")
    }

    @ViewBuilder
    private func muscleButtons(counts: [MuscleGroup: Int]) -> some View {
        ForEach(MuscleGroup.allCases.filter { counts[$0, default: 0] > 0 || muscleFilters.contains($0) }, id: \.self) { muscle in
            let selected = muscleFilters.contains(muscle)
            let count = counts[muscle, default: 0]
            Button {
                if selected { muscleFilters.remove(muscle) }
                else { muscleFilters.insert(muscle) }
            } label: {
                HStack(spacing: 6) {
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(muscle.rawValue)
                    Text(count.formatted()).monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.liftAccentText : Color.liftText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(selected ? Color.liftControlTint.opacity(0.18) : Color.liftCard, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(muscle.rawValue), \(count) \(count == 1 ? "exercise" : "exercises")")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func winSplit(firstWins: Int, secondWins: Int, matchup: Snapshot) -> some View {
        let share = Double(firstWins) / Double(firstWins + secondWins)
        let firstPercent = Int((share * 100).rounded())
        let secondPercent = 100 - firstPercent
        return VStack(alignment: .leading, spacing: 8) {
            Text("Share of wins").font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftTextSecondary)
            Capsule().fill(LinearGradient(stops: [
                .init(color: .liftControlTint, location: 0),
                .init(color: .liftControlTint, location: CGFloat(share)),
                .init(color: .matchupRival, location: CGFloat(share)),
                .init(color: .matchupRival, location: 1)
            ], startPoint: .leading, endPoint: .trailing))
            .frame(height: 8)
            HStack {
                Text("\(firstPercent)%").foregroundStyle(Color.liftAccentText)
                Spacer(minLength: 8)
                Text("\(secondPercent)%").foregroundStyle(Color.matchupRival)
            }
            .font(.caption.weight(.bold))
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Share of wins. \(matchup.firstName), \(firstPercent) percent. \(matchup.secondName), \(secondPercent) percent.")
    }

    private func selector(_ title: String, name: String?, wins: Int, first: Bool) -> some View {
        let tint = first ? Color.liftAccentText : Color.matchupRival
        return Button { choose(first) } label: {
            (textSize.isAccessibilitySize
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
             : AnyLayout(HStackLayout(alignment: .center, spacing: 12))) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                    HStack(spacing: 6) {
                        Text(name ?? "Choose athlete")
                            .font(.headline)
                            .foregroundStyle(Color.liftText)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.liftTextSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if current != nil {
                    VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
                        Text("\(wins)")
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                        Text(wins == 1 ? "win" : "wins")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.liftTextSecondary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(current == nil ? "\(title), \(name ?? "Choose athlete")"
                            : "\(title), \(name ?? "Choose athlete"), \(wins) \(wins == 1 ? "win" : "wins")")
        .accessibilityIdentifier(first ? "compete.compare.first" : "compete.compare.second")
    }

    private func exerciseSections(
        _ rows: [RivalComparisonExercise], catalog: [String: TrainingExerciseCatalogItem], matchup: Snapshot
    ) -> some View {
        let grouped = Dictionary(grouping: rows, by: MetricFamily.init)
        let ordered = MetricFamily.allCases.flatMap { grouped[$0, default: []] }
        let page = Dictionary(grouping: ordered.prefix(pageSize), by: MetricFamily.init)
        return ForEach(MetricFamily.allCases, id: \.self) { family in
            if let section = page[family] {
                let maximum = grouped[family, default: []].reduce(0.0) { result, row in
                    max(result, row.first?.score(estimated: isEstimated) ?? 0, row.second?.score(estimated: isEstimated) ?? 0)
                }
                LiftCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(sectionTitle(family, maximum: maximum)).font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.liftTextSecondary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section) { row in
                            Divider()
                            exerciseRow(row, family: family, maximum: family == .unmatched ? 0 : maximum,
                                        exercise: catalog[row.id], matchup: matchup)
                        }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ family: MetricFamily, maximum: Double) -> String {
        let title: String
        switch family {
        case .weight: title = isEstimated ? "Estimated 1RM" : "Recorded load"
        case .reps: title = "Recorded reps"
        case .time: title = "Hold time"
        case .unmatched: return "Unmatched exercises"
        }
        return "\(title) · 0–\(metricText(maximum, family: family))"
    }

    private func exerciseRow(
        _ row: RivalComparisonExercise, family: MetricFamily, maximum: Double,
        exercise: TrainingExerciseCatalogItem?, matchup: Snapshot
    ) -> some View {
        let differentReps = row.compatible && !isEstimated && row.first?.kind == .weightReps && row.first?.reps != row.second?.reps
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let exercise {
                    ExerciseCatalogIcon(exercise: exercise)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.name).font(.headline)
                    if let winner = row.winner,
                       let first = row.first?.score(estimated: isEstimated),
                       let second = row.second?.score(estimated: isEstimated) {
                        let name = winner == 0 ? matchup.firstName : matchup.secondName
                        let lead = name == "You" ? "You lead" : "\(name) leads"
                        let amount = metricText(abs(first - second), family: family, isGap: true)
                        Text("\(lead) by \(amount)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(winner == 0 ? Color.liftAccentText : Color.matchupRival)
                    } else if row.compatible {
                        Text("Tie")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        let emptyEstimate = isEstimated && row.first == nil && row.second == nil
                        Text(emptyEstimate ? "No sets of 1–10 reps" :
                                row.first == nil || row.second == nil ? "One set available" : "Different or unavailable setups")
                            .font(.caption).foregroundStyle(Color.liftTextSecondary)
                    }
                    if differentReps {
                        Text("Different reps").font(.caption).foregroundStyle(Color.liftTextSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            pairedLayout {
                value(row.first, name: matchup.firstName, maximum: maximum, color: .liftAccentText)
                value(row.second, name: matchup.secondName, maximum: maximum, color: .matchupRival)
            }
            if row.first != nil || row.second != nil {
                DisclosureGroup {
                    pairedLayout {
                        recordedDetail(row.first, name: matchup.firstName)
                        recordedDetail(row.second, name: matchup.secondName)
                    }
                    .padding(.vertical, 6)
                    if row.winner != nil,
                       let first = row.first?.score(estimated: isEstimated),
                       let second = row.second?.score(estimated: isEstimated),
                       metricText(first, family: family) == metricText(second, family: family) {
                        Text("The difference is smaller than the displayed increment.")
                            .font(.caption).foregroundStyle(Color.liftTextSecondary)
                    }
                } label: {
                    Text("Recorded details").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("compete.exercises.details.\(row.id)")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func pairedLayout<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        (textSize.isAccessibilitySize
         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
         : AnyLayout(HStackLayout(alignment: .top, spacing: 12))) {
            content()
        }
    }

    private func value(_ record: RivalComparisonRecord?, name: String, maximum: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Color.liftTextSecondary)
            if let record, let score = record.score(estimated: isEstimated) {
                Text(valueText(record, score: score, estimated: isEstimated))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                if maximum > 0 {
                    ProgressView(value: score, total: maximum).tint(color).accessibilityHidden(true)
                }
            } else {
                Text("No set available").font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func recordedDetail(_ record: RivalComparisonRecord?, name: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.subheadline.weight(.semibold))
            if let record, let score = record.score(estimated: false) {
                Text(valueText(record, score: score, estimated: false))
                    .foregroundStyle(Color.liftText)
                if !record.publishedProfile {
                    Text([record.equipment.rawValue, record.variation, record.perHand ? "Per hand" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                }
                Text(record.publishedProfile ? "Published workout set" : record.source)
                Text(record.performedAt.formatted(date: .abbreviated, time: .omitted))
            } else {
                Text("No set available")
            }
        }
        .font(.caption)
        .foregroundStyle(Color.liftTextSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func metricText(_ value: Double, family: MetricFamily, isGap: Bool = false) -> String {
        let displayValue = family == .weight ? MeasurementFormatting.displayWeight(value, unit: unit) : value
        let unitLabel = switch family {
        case .weight: unit.shortLabel
        case .reps: displayValue == 1 ? "rep" : "reps"
        case .time: "s"
        case .unmatched: ""
        }
        if isGap && displayValue < 0.05 {
            return "less than \(0.1.formatted()) \(unitLabel)"
        }
        return "\(displayValue.formatted(.number.precision(.fractionLength(0...1)))) \(unitLabel)"
    }

    private func valueText(_ record: RivalComparisonRecord, score: Double, estimated: Bool) -> String {
        if record.kind == .weightReps {
            let weight = metricText(score, family: .weight)
            return estimated ? weight : "\(weight) × \(record.reps)"
        }
        let value = metricText(score, family: record.kind.isTimed ? .time : .reps)
        guard let kilograms = record.kilograms else { return value }
        let load = MeasurementFormatting.formatDisplayedWeight(kilograms, unit: unit)
        return "\(value) · \(load) \(record.kind == .assistedBodyweight ? "assistance" : "added load")"
    }

    @MainActor
    private func load() async {
        snapshot = nil
        error = nil
        guard let secondID, firstID != secondID, appState.canPresentRemoteData else { return }
        let owner = appState.currentProfile.id
        let requestIdentity = identity
        let request = UUID()
        requestID = request
        do {
            let blocks = try await appState.serviceContainer.social.blocks(viewerID: owner)
            guard blocks.allSatisfy({ $0.blockedID != firstID && $0.blockedID != secondID }) else {
                throw LiftRankServiceError.permissionDenied
            }
            async let first = name(for: firstID, viewerID: owner)
            async let second = name(for: secondID, viewerID: owner)
            async let records = appState.serviceContainer.lifts.rivalComparison(firstID: firstID, secondID: secondID, viewerID: owner)
            let result = try await (first, second, records)
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            let catalog = appState.trainingExerciseLibrary
            let recorded = RivalComparisonExercise.rows(records: result.2, firstID: firstID, secondID: secondID,
                                                         catalog: catalog, estimated: false)
            let estimated = RivalComparisonExercise.rows(records: result.2, firstID: firstID, secondID: secondID,
                                                          catalog: catalog, estimated: true)
            snapshot = .init(identity: requestIdentity, firstName: result.0, secondName: result.1,
                             recorded: recorded, estimated: estimated)
        } catch {
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            self.error = (error as? LiftRankServiceError) == .permissionDenied
                ? "One of these athletes is private or unavailable. You can choose another athlete."
                : "Couldn’t load shared exercises. Try again."
        }
    }

    private func name(for id: UUID, viewerID: UUID) async throws -> String {
        if id == viewerID { return "You" }
        guard let profile = try await appState.profileStore.publicProfile(userID: id) else {
            throw LiftRankServiceError.permissionDenied
        }
        return profile.displayName
    }
}

private struct SavedCompeteView: View {
    @EnvironmentObject private var appState: AppState
    let open: (UUID, SavedComparisonSettings) -> Void
    @State private var rows: [Row] = []
    @State private var revision: String?
    @State private var nextID: UUID?
    @State private var loadedIdentity: String?
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var error: String?
    @State private var requestID = UUID()

    private struct Row: Identifiable {
        var id: UUID { bookmark.id }
        let bookmark: SavedComparison
        let name: String

        var summary: String {
            let settings = bookmark.settings
            let group = LiftComparisonGroup(rawValue: settings.group)?.title ?? settings.group
            let metric = settings.metric == "estimated" ? "Estimated 1RM" : "Recorded set"
            return "\(group) · \(metric) · \(settings.unit)"
        }
    }

    private var identity: String { "\(appState.currentProfile.id)|\(appState.remotePresentationGeneration)" }

    var body: some View {
        List {
            if isLoading || loadedIdentity != identity { ProgressView("Loading saved comparisons…") }
            if loadedIdentity == identity {
                if let error {
                    LiftEmptyState(title: "Saved comparisons unavailable", message: error, actionTitle: "Retry",
                                   action: { Task { await load() } })
                }
                if !isLoading && rows.isEmpty && error == nil {
                    LiftEmptyState(title: "No saved comparisons", message: "Save a Head-to-head matchup to find it here.")
                }
                ForEach(rows) { row in
                    Button {
                        open(row.id, row.bookmark.settings)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.name).font(.headline)
                                Text(row.summary)
                                    .font(.subheadline).foregroundStyle(Color.liftTextSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.liftTextSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { Task { await remove(row.id) } }
                            .disabled(isSaving)
                    }
                }
                if let nextID {
                    Button("Load more") { Task { await load(after: nextID) } }.disabled(isLoading)
                        .frame(minHeight: 44)
                }
            }
        }
        .task(id: identity) { await load() }
        .refreshable { await load() }
    }

    private func load(after: UUID? = nil) async {
        let owner = appState.currentProfile.id
        let requestIdentity = identity
        guard appState.canPresentRemoteData else { return }
        let request = UUID()
        requestID = request
        isLoading = true
        error = nil
        if after == nil { rows = []; revision = nil; nextID = nil }
        defer { if requestID == request { isLoading = false } }
        do {
            let page = try await appState.serviceContainer.lifts.savedComparisons(viewerID: owner, after: after)
            if after != nil, page.revision != revision {
                throw LiftRankServiceError.server("Saved comparisons changed. Reload the list.")
            }
            var result: [Row] = []
            for bookmark in page.items {
                try Task.checkCancellation()
                if let profile = try await appState.profileStore.publicProfile(userID: bookmark.id) {
                    result.append(.init(bookmark: bookmark, name: profile.displayName))
                }
            }
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            rows += result
            revision = page.revision
            nextID = page.nextTargetID
            loadedIdentity = requestIdentity
        } catch {
            guard requestID == request, requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
            rows = []
            nextID = nil
            loadedIdentity = requestIdentity
            self.error = "Couldn’t load your saved comparisons. Try again."
        }
    }

    private func remove(_ id: UUID) async {
        let owner = appState.currentProfile.id
        let requestIdentity = identity
        guard let revision, loadedIdentity == requestIdentity, appState.canPresentRemoteData, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        var mutationFailed = false
        do {
            try await appState.serviceContainer.lifts.updateSavedComparison(viewerID: owner, targetID: id, revision: revision, settings: nil)
        } catch { mutationFailed = true }
        guard requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
        let confirmed = mutationFailed
            ? (try? await appState.serviceContainer.lifts.savedComparison(viewerID: owner, targetID: id))
            : nil
        guard requestIdentity == identity, appState.canPresentRemoteData, !Task.isCancelled else { return }
        await load()
        if mutationFailed, requestIdentity == identity, confirmed == nil || confirmed?.bookmark != nil {
            error = "Couldn’t confirm removal. Check the refreshed list before trying again."
        }
    }
}
