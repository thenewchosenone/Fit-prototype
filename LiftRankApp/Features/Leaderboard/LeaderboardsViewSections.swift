import SwiftUI

extension LeaderboardsView {
    @ViewBuilder
    var featureBody: some View {
        if isActiveTab {
            leaderboardContent
        } else {
            AppBackground {
                Color.clear
            }
        }
    }

    private var leaderboardContent: some View {
        let leaderboardEntries = appState.canPresentRemoteData ? allEntries : []
        let matchingEntries = visibleEntries(from: leaderboardEntries)
        let entries = Array(matchingEntries.prefix(leaderboardPage * 100))
        let currentEntry = leaderboardEntries.first { $0.profile.id == appState.currentProfile.id }
        let showsMovement = matchingEntries.contains { $0.rankMovement != 0 }

        return AppBackground {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            competitionLinks
                            LeaderboardTabBar(selection: rankingTypeBinding, types: availableRankingTypes)
                            filterBar.padding(.top, 8).padding(.bottom, 10)
                            activeFilterChips.padding(.bottom, 8)

                            if let currentEntry, !appState.isLeaderboardRequestPending, appState.competitionStore.leaderboardError == nil {
                                standingCard(currentEntry, resultCount: leaderboardEntries.count)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                            }

                            (dynamicTypeSize.isAccessibilitySize
                             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                             : AnyLayout(HStackLayout(spacing: 8))) {
                                Text(appState.isLeaderboardRequestPending
                                     ? "Updating results…"
                                     : appState.competitionStore.leaderboardError != nil
                                        ? "Results unavailable"
                                        : "\(matchingEntries.count) \(matchingEntries.count == 1 ? "lifter" : "lifters")\(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " found") · \(appState.leaderboardFilters.timeRange)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.liftMuted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button {
                                    showsRankingExplanation.toggle()
                                } label: {
                                    Label("How ranks work", systemImage: "info.circle")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.liftAccentText)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(showsRankingExplanation ? "Expanded" : "Collapsed")
                            }
                            .padding(.horizontal, 16)

                            if let selfReportedRankScopeMessage {
                                Text(selfReportedRankScopeMessage)
                                    .font(.caption)
                                    .foregroundStyle(Color.liftMuted)
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 8)
                            }

                            Group {
                                if showsRankingExplanation {
                                    let explanation = switch appState.leaderboardFilters.rankingType {
                                    case .relativeTotal: "Relative total divides each lifter’s best bench press, squat, and deadlift total by their bodyweight."
                                    case .total: "Total adds each lifter’s best eligible bench press, squat, and deadlift. You can rank with one or two of these lifts; missing lifts add nothing to your total. A dash means there is no eligible record for that movement in this category. Video evidence and review approval are separate."
                                    case .absolute: "Absolute ranks lifters by the heaviest eligible lift. Choose an exercise to compare the same movement."
                                    case .poundForPound: "Pound-for-pound divides the lifted weight by bodyweight. A higher multiple ranks higher."
                                    case .mostImproved: "Most improved ranks percentage gains over each lifter’s earlier best for the same exercise. It compares eligible lifts within the selected time range: \(appState.leaderboardFilters.timeRange.lowercased()). At least two results are needed for a comparison."
                                    }
                                    Text(explanation)
                                        .font(.caption)
                                        .foregroundStyle(Color.liftMuted)
                                        .padding(.horizontal, 16)
                                        .padding(.bottom, 8)
                                }
                            }
                            if showsRankingExplanation, let evidenceMessage = leaderboardEvidenceMessage {
                                Text(evidenceMessage).font(.caption).foregroundStyle(Color.liftMuted)
                                    .padding(.horizontal, 16).padding(.bottom, 8)
                            }

                            if isSearchVisible || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                searchField
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 10)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }

                            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               appState.canPresentRemoteData,
                               !athleteSearchResults.isEmpty {
                                athleteSearchSection
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 12)
                            }

                            if !appState.canPresentRemoteData || appState.isLeaderboardRequestPending {
                                leaderboardLoadingState
                                    .padding(.horizontal, 16)
                                    .padding(.top, 12)
                            } else if let leaderboardError = appState.competitionStore.leaderboardError {
                                leaderboardErrorState(leaderboardError)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 12)
                            } else if entries.isEmpty {
                                emptyState
                                    .padding(.horizontal, 16)
                                    .padding(.top, 12)
                            } else {
                                Section {
                                    LazyVStack(spacing: 0) {
                                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                            Button {
                                                appState.selectedProfile = entry.profile
                                            } label: {
                                                CompactLeaderboardRow(
                                                    entry: entry,
                                                    rankingType: appState.leaderboardFilters.rankingType,
                                                    isCurrentUser: entry.profile.id == appState.currentProfile.id,
                                                    preferredUnit: appState.currentProfile.preferredUnit,
                                                    isExerciseLeaderboard: appState.leaderboardFilters.exerciseID != nil,
                                                    showsGym: appState.leaderboardFilters.gymID == nil,
                                                    showsMovement: showsMovement
                                                )
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("leaderboard.athlete.\(entry.profile.id.uuidString)")
                                            .accessibilityValue(entry.profile.id == appState.currentProfile.id ? "Current user" : "Other athlete")
                                            .id(entry.profile.id)

                                            if index < entries.count - 1 {
                                                Divider()
                                                    .overlay(Color.liftOverlay)
                                                    .padding(.leading, 72)
                                            }
                                        }

                                        if entries.count < matchingEntries.count {
                                            Button {
                                                leaderboardPage += 1
                                            } label: {
                                                Text("Load more lifters")
                                                    .font(LiftTypography.rowEmphasis)
                                                    .frame(maxWidth: .infinity, minHeight: 48)
                                            }
                                            .buttonStyle(.plain)
                                            .foregroundStyle(Color.liftAccentText)
                                            .accessibilityLabel("Load next 100 leaderboard entries")
                                        }
                                    }
                                    .background(Color.liftCard)
                                } header: {
                                    LeaderboardTableHeader(resultCount: matchingEntries.count, valueTitle: valueColumnTitle, showsMovement: showsMovement)
                                }
                            }
                        }
                        .padding(.bottom, 16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable { await appState.refreshLeaderboard(force: true) }
                    .onAppear {
                        appState.normalizeLeaderboardFilters()
                        focusCurrentUserIfNeeded(using: proxy)
                    }
                    .onChange(of: appState.leaderboardFocusRequestID) { _, _ in
                        focusCurrentUserIfNeeded(using: proxy)
                    }
                }
            }
        }
            .navigationTitle("Rankings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.showingSubmitSheet = true
                    } label: {
                        Label("Submit lift", systemImage: "plus.circle.fill")
                    }
                    .accessibilityLabel("Submit a lift")
                    .accessibilityIdentifier("leaderboard.submitLift")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    moreFiltersControl
                    Button {
                        Haptics.light()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            isSearchVisible.toggle()
                            if !isSearchVisible { searchText = "" }
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel(isSearchVisible ? "Hide leaderboard search" : "Search leaderboard")
                    .accessibilityIdentifier("leaderboard.search.toggle")
                }
            }
            .sheet(item: $activeSelector) { selector in
                LeaderboardOptionSheet(
                    title: selector.title,
                    options: options(for: selector),
                    selectedID: selectedOptionID(for: selector),
                    isSearchable: selector == .exercise || selector == .scope,
                    searchPrompt: selector == .exercise ? "Search exercises" : "Search locations or gyms"
                ) { optionID in
                    apply(optionID, for: selector)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .alert("Custom rep count", isPresented: $showingCustomRepInput) {
                TextField("Reps", text: $customRepText)
                    .keyboardType(.numberPad)
                Button("Cancel", role: .cancel) { customRepText = "" }
                Button("Apply") {
                    if let reps = Int(customRepText), reps > 0 {
                        appState.leaderboardFilters.repetitionCount = reps
                    }
                    customRepText = ""
                }
            } message: {
                Text("Enter the exact number of repetitions to include.")
            }
            .onChange(of: searchText) { _, _ in leaderboardPage = 1 }
            .task(id: "\(appState.remotePresentationGeneration)|\(appState.canPresentRemoteData)|\(searchText)") {
                athleteSearchResults = []
                guard appState.canPresentRemoteData else { return }
                let generation = appState.remotePresentationGeneration
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard query.count >= 2 else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                let results = await appState.searchAthletes(query)
                guard !Task.isCancelled, appState.remotePresentationGeneration == generation else { return }
                athleteSearchResults = results
            }
            .task(id: "\(appState.remotePresentationGeneration)|\(appState.canPresentRemoteData)|\(appState.leaderboardRequestKey)") {
                guard appState.canPresentRemoteData else { return }
                if lastRefreshedLeaderboardRequestKey != appState.leaderboardRequestKey { leaderboardPage = 1 }
                lastRefreshedLeaderboardRequestKey = appState.leaderboardRequestKey
                guard appState.isLeaderboardRequestPending else { return }
                await appState.refreshLeaderboard()
            }
            .onChange(of: appState.isLeaderboardRequestPending) { _, pending in
                guard !pending, appState.canPresentRemoteData, appState.competitionStore.leaderboardError == nil else { return }
                let count = visibleEntries(from: allEntries).count
                leaderboardPage = min(leaderboardPage, max(1, (count + 99) / 100))
            }
    }

    private var competitionLinks: some View {
        (dynamicTypeSize.isAccessibilitySize
         ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
         : AnyLayout(HStackLayout(spacing: 8))) {
            NavigationLink {
                CompeteView()
            } label: {
                Label("Compete", systemImage: "person.2")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("leaderboard.compete")
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 4) }
            NavigationLink {
                CompeteView(route: .init(screen: .saved))
            } label: {
                Label("Saved comparisons", systemImage: "bookmark")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("leaderboard.savedComparisons")
        }
        .buttonStyle(.plain)
        .font((dynamicTypeSize.isAccessibilitySize ? Font.caption : .subheadline).weight(.semibold))
        .foregroundStyle(Color.liftAccentText)
        .padding(.horizontal, LiftDesign.screenHorizontalPadding)
        .padding(.vertical, 4)
    }

    private func standingCard(_ entry: LeaderboardEntry, resultCount: Int) -> some View {
        let value = RankingFormatting.leaderboardValueText(
            for: entry,
            rankingType: appState.leaderboardFilters.rankingType,
            preferredUnit: appState.currentProfile.preferredUnit
        )
        let population = resultCount == 200
            ? "Top 200 shown"
            : "\(resultCount) eligible \(resultCount == 1 ? "athlete" : "athletes")"
        return Button {
            searchText = ""
            appState.leaderboardFocusRequestID = UUID()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your standing")
                    .font(.headline)
                    .foregroundStyle(Color.liftText)
                (dynamicTypeSize.isAccessibilitySize
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                 : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))) {
                    Text("#\(entry.rank)")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Color.liftAccentText)
                    Text(value)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.liftText)
                }
                .monospacedDigit()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(population)
                        .foregroundStyle(Color.liftTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Color.liftAccentText)
                        .accessibilityHidden(true)
                }
                .font(.caption.weight(.semibold))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liftSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your standing, rank \(entry.rank), \(value), \(population)")
        .accessibilityHint("Jumps to your result")
        .accessibilityIdentifier("leaderboard.jumpToMyRank")
    }

    private var leaderboardLoadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(Color.liftAccentText)
            Text("Updating leaderboard")
                .font(.headline)
            Text("Loading the selected ranking.")
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Updating leaderboard")
    }

    private func leaderboardErrorState(_ message: String) -> some View {
        LiftCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Leaderboard unavailable", systemImage: "exclamationmark.triangle.fill")
                    .font(LiftTypography.cardTitle)
                    .foregroundStyle(Color.liftGold)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color.liftMuted)
                Button {
                    Task { await appState.refreshLeaderboard(force: true) }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(LiftCompactProminentButtonStyle())
                .accessibilityIdentifier("leaderboard.retry")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("leaderboard.error")
    }
}
