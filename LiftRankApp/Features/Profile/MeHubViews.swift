import SwiftUI

enum MeRoute: Hashable {
    case publicProfile
    case gyms
}

struct MeHubContentView<Details: View>: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var section: ProfileSection
    let rank: Int?
    let canShare: Bool
    @ViewBuilder let details: () -> Details
    @State private var selectedTopLiftCard: TopLiftCardDestination?

    var body: some View {
        let profile = appState.currentProfile
        let tierSummary = appState.strengthTierSummary
        let displayName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Your profile" : profile.displayName
        let handle = profile.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Add a username in Edit Profile" : "@\(profile.username)"

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                (dynamicTypeSize >= .xxLarge
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                 : AnyLayout(HStackLayout(alignment: .top, spacing: 12))) {
                    ProfileAvatar(profile: profile, size: 64, accent: .liftAccentText)
                        .overlay {
                            Circle().strokeBorder(Color.liftAccentText.opacity(0.45), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("me.profileHeader")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.title.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(handle)
                            .font(.caption)
                            .foregroundStyle(profile.username.isEmpty ? Color.liftAccentText : Color.liftMuted)
                        Text("Rival Tier · \(tierSummary.overallTier.label)")
                            .font(LiftTypography.compactEmphasis)
                            .foregroundStyle(Color.liftText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.liftControlTint.opacity(0.14), in: Capsule())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    compactHeaderIconButton("gearshape", "Open settings", accessibilityIdentifier: "me.header.settings") {
                        appState.showingSettings = true
                    }
                }

                (dynamicTypeSize >= .xxLarge
                 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                 : AnyLayout(HStackLayout(spacing: 8))) {
                    profileActions
                }

                if let bio = profile.bio, !bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(bio)
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ProfileSectionNavigation(selection: $section, sections: [.overview, .submissions, .prVideos, .history, .awards])
            if section == .overview { overview }
        }
        .sheet(item: $selectedTopLiftCard) { destination in
            TopLiftCardDetailSheet(destination: destination)
                .environmentObject(appState)
                .presentationDetents([.large])
        }
    }

    private var overview: some View {
        let profile = appState.currentProfile
        let preferredUnit = profile.preferredUnit
        let trainingStats = appState.competitiveStatistics
        return VStack(alignment: .leading, spacing: 16) {
            let bestStrengthLifts = Dictionary(uniqueKeysWithValues: ["bench", "squat", "deadlift"].compactMap { exerciseID in
                RankingCalculator.bestSubmittedLift(exerciseID: exerciseID, repetitions: 1, submissions: appState.currentUserLifts)
                    .map { (exerciseID, $0) }
            })
            let hasSubmittedLifts = bestStrengthLifts["bench"] != nil || bestStrengthLifts["squat"] != nil || bestStrengthLifts["deadlift"] != nil
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Strength records").font(.headline)
                    Spacer()
                    if let rank {
                        Button { appState.selectedTab = 1 } label: {
                            Label("#\(rank) overall", systemImage: "trophy.fill")
                                .foregroundStyle(Color.liftAccentText)
                        }
                        .accessibilityLabel("Verified total rank \(rank). View rankings")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: LiftDesign.minimumTouchTarget)
                if hasSubmittedLifts {
                    let breakdown = RankingCalculator.powerliftingBreakdown(for: profile.id, lifts: appState.currentUserLifts)
                    let groupCount = [breakdown.benchKilograms, breakdown.squatKilograms, breakdown.deadliftKilograms].compactMap { $0 }.count
                    Button {
                        selectedTopLiftCard = .totalStrength(breakdown)
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Submitted three-lift total · \(groupCount)/3")
                                    .font(.caption)
                                    .foregroundStyle(Color.liftMuted)
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(RankingCalculator.format(MeasurementFormatting.convert(breakdown.totalKilograms, from: .kilograms, to: preferredUnit)))
                                        .font(.largeTitle.weight(.bold))
                                        .foregroundStyle(Color.liftAccentText)
                                        .monospacedDigit()
                                    Text(preferredUnit.shortLabel)
                                        .font(.headline)
                                        .foregroundStyle(Color.liftMuted)
                                }
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.subheadline)
                                .foregroundStyle(Color.liftAccentText)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget, alignment: .leading)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Total submitted strength, \(MeasurementFormatting.formatDisplayedWeight(breakdown.totalKilograms, unit: preferredUnit)). View breakdown")
                    .accessibilityValue("\(groupCount) of 3 lift groups")
                    .accessibilityHint("Shows the submitted one-rep-max lifts included in your total")
                } else {
                    Text("Your strength story starts here.")
                        .font(.title3.weight(.semibold))
                    Text("Submit a one-rep max for bench press, squat, or deadlift to start your record.")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftMuted)
                }
                Divider().overlay(Color.liftSeparator)
                Text("Best submitted 1RM")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .topLeading), count: dynamicTypeSize >= .xxLarge ? 1 : 3), alignment: .leading, spacing: 8) {
                    topLiftCardButton("Bench", exerciseID: "bench", lift: bestStrengthLifts["bench"], preferredUnit: preferredUnit)
                    topLiftCardButton("Squat", exerciseID: "squat", lift: bestStrengthLifts["squat"], preferredUnit: preferredUnit)
                    topLiftCardButton("Deadlift", exerciseID: "deadlift", lift: bestStrengthLifts["deadlift"], preferredUnit: preferredUnit)
                }
                Button("Submit lift") { appState.showingSubmitSheet = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.liftAccentText)
                    .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget, alignment: .trailing)
                    .accessibilityIdentifier("me.section.topLifts")
            }
            .padding(16)
            .liftSurface()
            .accessibilityIdentifier("me.trainingDetails")

            (dynamicTypeSize >= .xxLarge
             ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
             : AnyLayout(HStackLayout(alignment: .top, spacing: 8))) {
                meHeaderStat("Workouts", trainingStats.totalWorkouts.formatted(), detail: "all time") {
                    section = .history
                }
                .accessibilityIdentifier("me.workoutsStat")
                meHeaderStat("Workout PRs", trainingStats.prCount.formatted(), detail: "lifetime events") {
                    openTrainingProgress(category: .strength)
                }
                meHeaderStat("Weekly streak", "\(appState.workoutStreak())w", detail: "current") {
                    openTrainingProgress(category: .consistency)
                }
            }

            .padding(.vertical, 6)

            details()

            CompactSectionHeader(title: "Your training")
                .accessibilityIdentifier("me.section.awardsHistory")
            VStack(spacing: 0) {
                Button { section = .awards } label: {
                    let latest = appState.achievementUnlocks.max { $0.unlockedAt < $1.unlockedAt }
                    meRow("Rival tier & awards", latest.map { "Latest award · \($0.title)" } ?? "Strength milestones, records, and progress", "trophy.fill")
                }
                .accessibilityIdentifier("me.awards")
                Divider().overlay(Color.liftSeparator).padding(.leading, 66)
                Button { section = .history } label: {
                    meRow("Workout history", "Your private completed workouts", "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("me.workoutHistory")
                Divider().overlay(Color.liftSeparator).padding(.leading, 66)
                Button { section = .submissions } label: {
                    meRow("Lift submissions", "All attempts, evidence, and sharing", "chart.xyaxis.line")
                }
                .accessibilityIdentifier("me.personalProfile")
                Divider().overlay(Color.liftSeparator).padding(.leading, 66)
                Button {
                    openTrainingProgress(category: appState.currentProfile.trainingFocus?.startingCategory ?? .consistency)
                } label: {
                    meRow("Training progress", "Consistency, strength, muscle, and body trends", "chart.line.uptrend.xyaxis")
                }
            }
            .buttonStyle(.plain)
            .liftSurface()

            CompactSectionHeader(title: "Community")
            VStack(spacing: 0) {
                if appState.features.forum {
                    NavigationLink {
                        FriendTrainingActivityView()
                            .navigationTitle("Friend activity")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        meRow("Friend activity", "Shared workouts, friends, and requests", "person.2.fill")
                    }
                    .accessibilityIdentifier("me.friendActivity")
                    Divider().overlay(Color.liftSeparator).padding(.leading, 66)
                }
                NavigationLink(value: MeRoute.gyms) {
                    meRow(
                        "Gyms",
                        "Primary: \(appState.currentProfile.primaryGymName.isEmpty ? "none selected" : appState.currentProfile.primaryGymName) · \(appState.joinedGymCount) joined",
                        "building.2.fill"
                    )
                }
                .accessibilityIdentifier("me.gyms")
            }
            .buttonStyle(.plain)
            .liftSurface()

        }
    }

    @ViewBuilder
    private var profileActions: some View {
        Button {
            appState.showingEditProfile = true
        } label: {
            Text("Edit profile")
        }
        .buttonStyle(LiftCompactProminentButtonStyle())
        .accessibilityLabel("Edit athlete profile")
        .accessibilityIdentifier("me.header.editProfile")
        NavigationLink(value: MeRoute.publicProfile) {
            Text("View as public")
        }
        .buttonStyle(LiftSecondaryButtonStyle())
        .accessibilityLabel("View as public")
        .accessibilityIdentifier("me.publicProfile")
        if canShare {
            ProfileShareButton(profileID: appState.currentProfile.id)
        }
    }

    private func topLiftCardButton(
        _ title: String,
        exerciseID: String,
        lift: LiftSubmission?,
        preferredUnit: UnitSystem
    ) -> some View {
        Button {
            selectedTopLiftCard = lift.map(TopLiftCardDestination.submitted)
                ?? .exerciseHistory(id: exerciseID, name: title)
        } label: {
            topLiftCard(title, lift: lift, preferredUnit: preferredUnit)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lift == nil ? "View past \(title.lowercased()) workout lifts" : "View submitted \(title.lowercased()) lift")
        .accessibilityValue(lift.map { "\(MeasurementFormatting.formatDisplayedWeight($0.normalizedWeightKilograms, unit: preferredUnit)), \($0.resolvedEvidenceStatus.displayName)" } ?? "No submitted one-rep max")
        .accessibilityHint(lift == nil ? "Shows matching workout sets and lets you submit one" : "Shows details for this submitted lift")
    }

    private func openTrainingProgress(category: TrackerProgressCategory) {
        appState.router.progressCategory = category
        appState.trainingTrackerStartOnProgress = true
        appState.requestedTrackerSegment = "Progress"
        appState.selectedTab = 2
    }

    private func compactHeaderIconButton(
        _ systemImage: String,
        _ accessibilityLabel: String,
        accessibilityIdentifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 30, height: 30)
                .background(Color.liftCard)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.liftSurfaceBorder, lineWidth: 1))
        }
        .frame(width: LiftDesign.minimumTouchTarget, height: LiftDesign.minimumTouchTarget)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func meHeaderStat(_ title: String, _ value: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                Text(title).font(.caption)
                HStack(spacing: 3) {
                    Text(detail)
                    Image(systemName: "chevron.right")
                        .accessibilityHidden(true)
                }
                .font(.caption2)
                .foregroundStyle(Color.liftMuted)
            }
            .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.liftText)
        .accessibilityElement(children: .combine)
        .accessibilityHint(title == "Workouts" ? "Opens workout history" : "Opens matching training progress")
    }

    private func topLiftCard(_ title: String, lift: LiftSubmission?, preferredUnit: UnitSystem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title).font(.caption).foregroundStyle(Color.liftMuted)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
                    .accessibilityHidden(true)
            }
            Text(lift.map { MeasurementFormatting.formatDisplayedWeight($0.normalizedWeightKilograms, unit: preferredUnit) } ?? "—")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(lift?.resolvedEvidenceStatus.displayName ?? "No submitted 1RM")
                .font(.caption2)
                .foregroundStyle(Color.liftMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func meRow(_ title: String, _ subtitle: String, _ symbol: String, badge: String? = nil) -> some View {
        meRow(title, subtitle, symbol, badge: badge, isDestructive: false)
    }

    private func meRow(_ title: String, _ subtitle: String, _ symbol: String, badge: String? = nil, isDestructive: Bool = false) -> some View {
        let iconColor = isDestructive ? Color.liftRed : Color.liftMuted
        let textColor = isDestructive ? Color.liftRed : Color.liftText
        let chevronColor = isDestructive ? Color.liftRed : Color.liftMuted
        return HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(LiftTypography.rowEmphasis)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(iconColor)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(LiftTypography.rowEmphasis).foregroundStyle(textColor)
                Text(subtitle).font(.caption).foregroundStyle(Color.liftMuted)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if dynamicTypeSize.isAccessibilitySize, let badge {
                    Text(badge).font(LiftTypography.compactEmphasis).foregroundStyle(Color.liftGold)
                }
            }
            Spacer(minLength: 8)
            if let badge, !dynamicTypeSize.isAccessibilitySize {
                Text(badge)
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftGold)
            }
            Image(systemName: "chevron.right")
                .font(LiftTypography.compactEmphasis)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(chevronColor)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

struct AwardsView: View {
    var body: some View {
        AppBackground {
            ScrollView {
                AwardsContent()
                    .padding(16)
                    .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Awards")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AwardsContent: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedAward: Achievement?
    @State private var rivalTierShareImage: Image?
    @State private var showsAllUnlockedAwards = false
    @State private var showsAllLockedAwards = false
    @State private var selectedLiftHistory: TopLiftCardDestination?

    var body: some View {
        let tierSummary = appState.strengthTierSummary
        let achievements = appState.achievements
        let unlockedTitles = Set(appState.achievementUnlocks.map(\.title))
        let unlockedAchievements = achievements.filter { unlockedTitles.contains($0.title) }
        let progressAchievements = achievements.filter { !unlockedTitles.contains($0.title) }
        let unlockDates = appState.achievementUnlocks.reduce(into: [String: Date]()) { dates, unlock in
            dates[unlock.title] = unlock.unlockedAt
        }
        let preferredUnit = appState.currentProfile.preferredUnit
        let bestStrengthLifts = appState.bestStrengthLifts
        let bestBench = bestStrengthLifts["bench"]
        let bestSquat = bestStrengthLifts["squat"]
        let bestDeadlift = bestStrengthLifts["deadlift"]
        let awardEligibleOneRepWeights = RankingCalculator.achievementEligibleOneRepWeights(
            lifts: appState.currentUserLifts,
            completedWorkouts: appState.completedWorkouts
        )
        let awardEligibleBench = awardEligibleOneRepWeights["bench"] ?? 0
        let awardEligibleSquat = awardEligibleOneRepWeights["squat"] ?? 0
        let awardEligibleDeadlift = awardEligibleOneRepWeights["deadlift"] ?? 0
        let totalPowerlifting = awardEligibleBench + awardEligibleSquat + awardEligibleDeadlift
        let bodyweightKilograms = RankingCalculator.poundsToKilograms(appState.currentProfile.bodyweightPounds)
        let bodyweightLogCount = appState.bodyweightEntries.reduce(0) { count, entry in
            count + (entry.actual == nil ? 0 : 1)
        }
        let liftCount = appState.currentUserLifts.count
        let closestAwardProgress = progressAwardItems(
            for: progressAchievements,
            stats: appState.competitiveStatistics,
            tierSummary: tierSummary,
            bestBench: awardEligibleBench,
            bestSquat: awardEligibleSquat,
            bestDeadlift: awardEligibleDeadlift,
            totalPowerlifting: totalPowerlifting,
            liftCount: liftCount,
            bodyweightLogCount: bodyweightLogCount,
            bodyweightKilograms: bodyweightKilograms
        )
        let featuredGoals = Array(closestAwardProgress.prefix(3))
        let featuredGoalTitles = Set(featuredGoals.map { $0.achievement.title })
        let otherProgressAchievements = progressAchievements.filter { !featuredGoalTitles.contains($0.title) }
        let unlockedCount = unlockedAchievements.count
        let lockedCount = progressAchievements.count
        let otherAwardCount = otherProgressAchievements.count
        let visibleOtherAwards = showsAllLockedAwards ? otherProgressAchievements : Array(otherProgressAchievements.prefix(8))
        let otherAwardGroups = Dictionary(grouping: visibleOtherAwards, by: awardGroup(for:))
            .map { (key: $0.key, value: $0.value) }
            .sorted { $0.key < $1.key }
        return VStack(alignment: .leading, spacing: 18) {
                    if appState.isLoadingInitialTrainingData && unlockedCount == 0 {
                        ProgressView("Loading awards…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("awards.loading")
                    } else if unlockedCount == 0 && appState.workoutSyncStore.historySyncState == .needsAttention {
                        LiftEmptyState(
                            title: "Awards unavailable",
                            message: "Your workout history couldn’t sync.",
                            symbolName: "wifi.exclamationmark",
                            actionTitle: "Retry",
                            action: { Task { await appState.synchronizeCompletedWorkoutHistory() } }
                        )
                    } else {
                    HStack {
                        Label("\(unlockedCount) earned", systemImage: "medal.fill")
                        Spacer()
                        Text("\(lockedCount) remaining").foregroundStyle(Color.liftMuted)
                    }
                    .font(.subheadline.weight(.semibold))

                    rivalTierCard(tierSummary, preferredUnit: preferredUnit)

                    VStack(alignment: .leading, spacing: 12) {
                        CompactSectionHeader(title: "Closest awards")
                        if closestAwardProgress.isEmpty {
                            LiftEmptyState(title: "No progress data yet", message: "Keep training to see your next awards.", symbolName: "chart.xyaxis.line")
                        } else {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                                ForEach(featuredGoals, id: \.achievement.id) { item in
                                    awardTile(item.achievement, unlocked: false, status: item.status)
                                }
                            }
                        }
                    }

                    DisclosureGroup("Earned awards (\(unlockedCount))") {
                        if unlockedAchievements.isEmpty {
                            LiftEmptyState(title: "No awards yet", message: "Complete workouts and log lifts to unlock your first award.", symbolName: "medal.fill")
                        } else {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                                ForEach(showsAllUnlockedAwards ? unlockedAchievements : Array(unlockedAchievements.prefix(8))) { achievement in
                                    awardTile(achievement, unlocked: true, earnedAt: unlockDates[achievement.title])
                                }
                            }
                            if unlockedCount > 8 {
                                Button(showsAllUnlockedAwards ? "Show fewer" : "Show all \(unlockedCount) unlocked awards") {
                                    showsAllUnlockedAwards.toggle()
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.liftAccentText)
                            }
                        }
                    }

                    NavigationLink {
                        ProfileView(profile: appState.currentProfile, surface: .personal, initialSection: .timeline)
                    } label: {
                        HStack(spacing: 12) {
                            Label("Milestone timeline", systemImage: "clock.arrow.circlepath")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.liftMuted)
                        }
                        .foregroundStyle(Color.liftText)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                        .liftSurface(radius: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("awards.milestoneTimeline")
                    if let rivalTierShareImage {
                        ShareLink(
                            item: rivalTierShareImage,
                            preview: SharePreview(
                                "\(appState.currentProfile.displayName)'s Rival Tier",
                                image: rivalTierShareImage
                            )
                        ) {
                            Label("Share Rival Tier card", systemImage: "square.and.arrow.up")
                                .font(LiftTypography.cardTitle)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.liftGold)
                        .foregroundStyle(Color.liftBackground)
                        .accessibilityIdentifier("awards.shareRivalTier")
                    } else {
                        Button {
                            prepareRivalTierShareImage(summary: tierSummary)
                        } label: {
                            Label("Retry tier card", systemImage: "square.and.arrow.up")
                                .font(LiftTypography.cardTitle)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.liftGold)
                        .foregroundStyle(Color.liftBackground)
                        .accessibilityIdentifier("awards.shareRivalTier")
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        CompactSectionHeader(title: "Personal records")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                            ForEach(["bench", "squat", "deadlift", "total"], id: \.self) { metric in
                                switch metric {
                                case "bench":
                                    personalRecord(
                                        "Bench",
                                        exerciseID: "bench",
                                        best: bestBench,
                                        workoutEstimate: tierSummary.liftProgress.first { $0.exerciseID == "bench" }?.estimatedOneRepMaxKilograms,
                                        preferredUnit: preferredUnit
                                    )
                                case "squat":
                                    personalRecord(
                                        "Squat",
                                        exerciseID: "squat",
                                        best: bestSquat,
                                        workoutEstimate: tierSummary.liftProgress.first { $0.exerciseID == "squat" }?.estimatedOneRepMaxKilograms,
                                        preferredUnit: preferredUnit
                                    )
                                case "deadlift":
                                    personalRecord(
                                        "Deadlift",
                                        exerciseID: "deadlift",
                                        best: bestDeadlift,
                                        workoutEstimate: tierSummary.liftProgress.first { $0.exerciseID == "deadlift" }?.estimatedOneRepMaxKilograms,
                                        preferredUnit: preferredUnit
                                    )
                                default:
                                    totalRecord(preferredUnit: preferredUnit)
                                }
                            }
                        }
                    }

                    DisclosureGroup("Other awards (\(otherAwardCount))") {
                        ForEach(otherAwardGroups, id: \.key) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.key)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.liftMuted)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                                    ForEach(group.value) { achievement in
                                        awardTile(achievement, unlocked: false)
                                    }
                                }
                            }
                        }
                        if otherAwardCount > 8 {
                            Button(showsAllLockedAwards ? "Show fewer" : "Show all \(otherAwardCount) other awards") {
                                showsAllLockedAwards.toggle()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.liftAccentText)
                        }
                    }
                    }
                }
        .accessibilityIdentifier("awards.screen")
        .task {
            await appState.refreshProductionLifts()
        }
        .onAppear {
            appState.refreshAchievementUnlocks()
        }
        .onChange(of: appState.completedWorkoutsRevision) {
            appState.refreshAchievementUnlocks()
        }
        .onChange(of: appState.competitionStore.liftsRevision) {
            appState.refreshAchievementUnlocks()
        }
        .onChange(of: appState.bodyweightEntries) {
            appState.refreshAchievementUnlocks()
        }
        .onChange(of: appState.currentProfile.bodyweightPounds) {
            appState.refreshAchievementUnlocks()
        }
        .task(id: tierSummary) { prepareRivalTierShareImage(summary: tierSummary) }
        .sheet(item: $selectedAward) { achievement in
            let display = MeasurementFormatting.awardDisplay(for: achievement, unit: appState.currentProfile.preferredUnit)
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(display.title).font(.title2.bold())
                        Text(display.description)
                        strengthAwardDetails(for: achievement)
                        if let date = appState.achievementUnlocks.first(where: { $0.title == achievement.title })?.unlockedAt {
                            Text("Earned \(date.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }.padding(20)
                }
                .navigationTitle("Award details")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { selectedAward = nil }.labelStyle(.iconOnly) } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(item: $selectedLiftHistory) { destination in
            TopLiftCardDetailSheet(destination: destination)
                .environmentObject(appState)
                .presentationDetents([.large])
        }
    }

    @ViewBuilder
    private func strengthAwardDetails(for achievement: Achievement) -> some View {
        let title = achievement.title
        let unit = appState.currentProfile.preferredUnit
        let requirement: (ids: [String], target: Double?)? = {
            if let milestone = MeasurementFormatting.liftAwardMilestone(for: title) {
                let id = milestone.exercise == "Bench" ? "bench" : milestone.exercise.lowercased()
                return ([id], RankingCalculator.poundsToKilograms(milestone.pounds))
            }
            if let pounds = MeasurementFormatting.totalAwardPounds(for: title) {
                return (["bench", "squat", "deadlift"], RankingCalculator.poundsToKilograms(pounds))
            }
            if title.contains("Bodyweight"),
               let movement = ["Bench", "Squat", "Deadlift"].first(where: title.contains) {
                let bodyweight = appState.currentProfile.bodyweightPounds
                let target = bodyweight.isFinite && bodyweight > 0
                    ? RankingCalculator.poundsToKilograms(bodyweight) * (parseLeadingValue(from: title) ?? 1) : nil
                return ([movement.lowercased()], target)
            }
            return nil
        }()
        if let requirement {
            let singles = RankingCalculator.achievementEligibleOneRepWeights(
                lifts: appState.currentUserLifts, completedWorkouts: appState.completedWorkouts
            )
            let current = requirement.ids.reduce(0) { $0 + (singles[$1] ?? 0) }
            VStack(alignment: .leading, spacing: 10) {
                Text(requirement.ids.count == 1 ? "Best recorded single" : "Recorded-single total")
                    .font(.headline)
                if let target = requirement.target {
                    Text(MeasurementFormatting.awardWeightProgress(
                        currentKilograms: current, targetKilograms: target, unit: unit
                    ))
                    .monospacedDigit()
                } else {
                    Text(MeasurementFormatting.formatDisplayedWeight(current, unit: unit)).monospacedDigit()
                    Text("Log your bodyweight to calculate the target.")
                }
                Text(requirement.target == nil ? "Estimated 1RMs do not count toward this award." : "Current / target in your selected unit. The award title gives the exact rule. Estimated 1RMs do not count toward this award.")
                    .font(.caption).foregroundStyle(Color.liftMuted)
                ForEach(requirement.ids, id: \.self) { id in
                    singleAwardSource(exerciseID: id, kilograms: singles[id])
                }
            }
        }
    }

    @ViewBuilder
    private func singleAwardSource(exerciseID: String, kilograms: Double?) -> some View {
        if let kilograms {
            let submission = appState.currentUserLifts.first {
                !$0.hasUnavailableStatus && $0.repetitions == 1 && $0.resolvedModerationStatus != .rejected
                    && RankingCalculator.matchesExerciseID($0, exerciseID: exerciseID)
                    && $0.normalizedWeightKilograms == kilograms
            }
            let workout = appState.completedWorkouts.sorted { $0.completedAt > $1.completedAt }.first { workout in
                workout.completedWorkingSets.contains { set in
                    guard set.reps == 1, let weight = set.weight,
                          let exercise = workout.exercises.first(where: { $0.id == set.prescriptionID }),
                          RankingCalculator.strengthTierExerciseID(for: exercise) == exerciseID else { return false }
                    return MeasurementFormatting.normalizeToKilograms(weight, unit: set.recordedUnit) == kilograms
                }
            }
            if let workout {
                Text("\(exerciseID.capitalized): \(MeasurementFormatting.formatDisplayedWeight(kilograms, unit: appState.currentProfile.preferredUnit)) · \(workout.name) · \(LiftTimeFormatter.shortDateNoTime(workout.completedAt))")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            if let submission {
                Text("\(exerciseID.capitalized): \(MeasurementFormatting.formatDisplayedWeight(kilograms, unit: appState.currentProfile.preferredUnit)) · Lift submission · \(LiftTimeFormatter.shortDateNoTime(submission.performedAt))")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        } else {
            Text("\(exerciseID.capitalized): No recorded single yet")
                .font(.caption).foregroundStyle(Color.liftMuted)
        }
    }

    private func prepareRivalTierShareImage(summary: StrengthTierSummary) {
        let renderer = ImageRenderer(content: RivalTierShareCard(
            profile: appState.currentProfile,
            summary: summary,
            preferredUnit: appState.currentProfile.preferredUnit
        ))
        renderer.scale = 2
        rivalTierShareImage = renderer.uiImage.map(Image.init(uiImage:))
    }

    private func strengthLiftRow(_ lift: LiftTierProgress, preferredUnit: UnitSystem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(lift.exerciseName)
                    .font(LiftTypography.rowEmphasis)
                Spacer()
                Text(lift.estimatedOneRepMaxKilograms == nil ? "Not logged" : lift.currentTier.label)
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(lift.estimatedOneRepMaxKilograms == nil ? Color.liftMuted : Color.liftGold)
            }
            ProgressView(value: lift.progressToNextTier)
                .tint(.liftGold)
            HStack {
                Text(lift.estimatedOneRepMaxKilograms.map {
                    "Est. 1RM \(MeasurementFormatting.formatDisplayedWeight($0, unit: preferredUnit))"
                } ?? "Log or submit a set of 1–10 reps")
                Spacer()
                if let nextTier = lift.nextTier, let threshold = lift.nextThresholdMultiple {
                    Text("\(threshold.formatted(.number.precision(.fractionLength(0...2))))× BW to \(nextTier.label)")
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.liftMuted)
        }
        .accessibilityElement(children: .combine)
    }

    private func personalRecord(
        _ title: String,
        exerciseID: String,
        best: LiftSubmission?,
        workoutEstimate: Double?,
        preferredUnit: UnitSystem
    ) -> some View {
        let valueKilograms = best?.normalizedWeightKilograms ?? workoutEstimate
        return Button {
            selectedLiftHistory = best.map { .submitted($0) } ?? .exerciseHistory(id: exerciseID, name: title)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "trophy.fill").foregroundStyle(Color.liftGold)
                Text(title.uppercased()).font(LiftTypography.compactEmphasis).foregroundStyle(Color.liftMuted)
                Text(valueKilograms.map {
                    MeasurementFormatting.formatDisplayedWeight($0, unit: preferredUnit)
                } ?? "—")
                    .font(LiftTypography.cardTitle)
                Text(best != nil ? "Best submitted lift" : workoutEstimate != nil ? "Estimated 1RM from workouts" : "No workout lift yet")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 112, alignment: .leading).liftSurface()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View \(title) \(best != nil ? "submitted lift" : "workout history")")
        .accessibilityHint("Opens the evidence for this record")
    }

    private func totalRecord(preferredUnit: UnitSystem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "dumbbell.fill").foregroundStyle(Color.liftGold)
            Text("Total").font(LiftTypography.compactEmphasis).foregroundStyle(Color.liftMuted)
            Text(RankingFormatting.threeLiftTotalText(
                totalPounds: appState.powerliftingTotal,
                preferredUnit: preferredUnit
            ))
            .font(LiftTypography.cardTitle)
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 112, alignment: .leading).liftSurface()
    }

    private func awardTile(_ achievement: Achievement, unlocked: Bool, status: String? = nil, earnedAt: Date? = nil) -> some View {
        let display = MeasurementFormatting.awardDisplay(for: achievement, unit: appState.currentProfile.preferredUnit)
        let isGoal = status != nil
        return Button { selectedAward = achievement } label: {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: achievement.symbolName)
                .font(LiftTypography.sectionTitle)
                .foregroundStyle(unlocked || isGoal ? Color.liftGold : Color.liftMuted)
                .accessibilityHidden(true)
            Text(display.title).font(LiftTypography.rowEmphasis).foregroundStyle(unlocked || isGoal ? Color.liftText : Color.liftMuted).lineLimit(2)
                .accessibilityLabel("\(display.title), \(unlocked ? "earned" : "locked")")
            if let status {
                Text(status).font(.caption.weight(.semibold)).foregroundStyle(Color.liftAccentText)
            } else if unlocked, let earnedAt {
                Text("Earned \(earnedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
            } else if !unlocked {
                Text(display.description).font(.caption2).foregroundStyle(Color.liftMuted).lineLimit(2)
            }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 112, alignment: .leading).liftSurface()
        }.buttonStyle(.plain)
    }

    private func awardGroup(for achievement: Achievement) -> String {
        let title = achievement.title
        if title.contains("Verified") { return "Evidence-marked lifts" }
        if title.contains("Workouts") || title.contains("Workout") || title.contains("Training Hours") || title.contains("Reps") {
            return "Training milestones"
        }
        if MeasurementFormatting.liftAwardMilestone(for: title) != nil ||
            MeasurementFormatting.totalAwardPounds(for: title) != nil || title.hasSuffix(" Rival") {
            return "Strength milestones"
        }
        return "Other milestones"
    }

    private func rivalTierCard(_ tierSummary: StrengthTierSummary, preferredUnit: UnitSystem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("RIVAL TIER")
                        .font(.caption2.weight(.bold))
                        .tracking(1.2)
                        .foregroundStyle(Color.liftGold)
                    Text(tierSummary.overallTier.label)
                        .font(.title.weight(.bold))
                }
                Spacer()
                Image(systemName: "medal.fill")
                    .font(.title.weight(.bold))
                    .foregroundStyle(Color.liftGold)
            }
            Text(tierSummary.completedRequiredLiftCount == tierSummary.requiredLiftCount
                 ? "Your Rival Tier is your lowest tier across squat, bench press, and deadlift, using estimates from completed working sets and lift submissions."
                 : "Use completed working sets or lift submissions of 1–10 reps for squat, bench press, and deadlift. All three must meet the starting standard.")
                .font(.subheadline)
                .foregroundStyle(Color.liftMuted)
            ForEach(tierSummary.liftProgress) { lift in
                Button {
                    selectedLiftHistory = .exerciseHistory(id: lift.exerciseID, name: lift.exerciseName)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        strengthLiftRow(lift, preferredUnit: preferredUnit)
                        Text("Workout history").font(.caption).foregroundStyle(Color.liftAccentText)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(lift.exerciseName) workout history")
                .accessibilityHint("Opens workout history. Submitted lifts may also contribute to this tier.")
            }
        }
        .padding(14)
        .liftSurface(radius: 12)
    }

    private func progressAwardItems(
        for achievements: [Achievement],
        stats: CompetitiveStatistics,
        tierSummary: StrengthTierSummary,
        bestBench: Double,
        bestSquat: Double,
        bestDeadlift: Double,
        totalPowerlifting: Double,
        liftCount: Int,
        bodyweightLogCount: Int,
        bodyweightKilograms: Double
    ) -> [(achievement: Achievement, progress: Double, status: String)] {
        achievements.compactMap { achievement in
            guard let item = progressAward(
                for: achievement,
                stats: stats,
                tierSummary: tierSummary,
                bestBench: bestBench,
                bestSquat: bestSquat,
                bestDeadlift: bestDeadlift,
                totalPowerlifting: totalPowerlifting,
                liftCount: liftCount,
                bodyweightLogCount: bodyweightLogCount,
                bodyweightKilograms: bodyweightKilograms
            ) else { return nil }
            return (achievement: item.0, progress: item.1, status: item.2)
        }
        .sorted {
            if $0.progress == $1.progress {
                return $0.achievement.title < $1.achievement.title
            }
            return $0.progress > $1.progress
        }
    }

    private func progressAward(
        for achievement: Achievement,
        stats: CompetitiveStatistics,
        tierSummary: StrengthTierSummary,
        bestBench: Double,
        bestSquat: Double,
        bestDeadlift: Double,
        totalPowerlifting: Double,
        liftCount: Int,
        bodyweightLogCount: Int,
        bodyweightKilograms: Double
    ) -> (Achievement, Double, String)? {
        let title = achievement.title
        let preferredUnit = appState.currentProfile.preferredUnit
        let metric: (Double, String)?

        if title == "First Workout" {
            metric = metricProgress(current: Double(stats.totalWorkouts), target: 1, status: "\(stats.totalWorkouts) / 1 workout")
        } else if title.hasSuffix(" Workouts") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(stats.totalWorkouts), target: target, status: "\(stats.totalWorkouts) / \(Int(target)) workouts")
        } else if title == "First Lift Logged" {
            metric = metricProgress(current: Double(liftCount), target: 1, status: "\(liftCount) / 1 lift submission")
        } else if title.contains("Lifts Logged") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(liftCount), target: target, status: "\(liftCount) / \(Int(target)) lift submissions")
        } else if title == "First Verified Lift" {
            metric = metricProgress(current: Double(stats.verifiedLiftCount), target: 1, status: "\(stats.verifiedLiftCount) / 1 evidence-marked lift")
        } else if title == "Five Verified Lifts" || title == "Ten Verified Lifts" {
            let target = title == "Five Verified Lifts" ? 5.0 : 10.0
            metric = metricProgress(current: Double(stats.verifiedLiftCount), target: target, status: "\(stats.verifiedLiftCount) / \(Int(target)) evidence-marked lifts")
        } else if title.contains("Verified Lifts") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(stats.verifiedLiftCount), target: target, status: "\(stats.verifiedLiftCount) / \(Int(target)) evidence-marked lifts")
        } else if title == "First PR" {
            metric = metricProgress(current: Double(stats.prCount), target: 1, status: "\(stats.prCount) / 1 PR")
        } else if title.contains(" PRs") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(stats.prCount), target: target, status: "\(stats.prCount) / \(Int(target)) PRs")
        } else if title.hasSuffix(" Reps") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(stats.totalWorkingSetRepetitions), target: target, status: "\(stats.totalWorkingSetRepetitions) / \(Int(target)) reps")
        } else if title.hasSuffix(" Training Hours") {
            guard let targetHours = parseLeadingValue(from: title) else { return nil }
            let targetSeconds = targetHours * 60 * 60
            metric = metricProgress(
                current: stats.totalActiveTrainingTime,
                target: targetSeconds,
                status: MeasurementFormatting.awardMetricProgress(current: stats.totalActiveTrainingTime / 3600, target: targetHours, unit: "hrs")
            )
        } else if title == "Bodyweight Logged" {
            metric = metricProgress(current: Double(bodyweightLogCount), target: 1, status: "\(bodyweightLogCount) / 1 bodyweight log")
        } else if title.hasSuffix(" Bodyweight Logs") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            metric = metricProgress(current: Double(bodyweightLogCount), target: target, status: "\(bodyweightLogCount) / \(Int(target)) bodyweight logs")
        } else if title.hasSuffix(" Exercises Explored") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            let count = Set(appState.completedWorkouts.flatMap { $0.exercises.map(\.exerciseID) }).count
            metric = metricProgress(current: Double(count), target: target, status: "\(count) / \(Int(target)) exercises")
        } else if title.hasSuffix(" Gyms Joined") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            let count = appState.joinedGymCount
            metric = metricProgress(current: Double(count), target: target, status: "\(count) / \(Int(target)) gyms")
        } else if title.hasSuffix(" Programs Started") {
            guard let target = parseLeadingValue(from: title) else { return nil }
            let count = appState.workoutPlans.count
            metric = metricProgress(current: Double(count), target: target, status: "\(count) / \(Int(target)) programs")
        } else if let liftMilestone = MeasurementFormatting.liftAwardMilestone(for: title) {
            let current = liftMilestone.exercise == "Bench" ? bestBench : (liftMilestone.exercise == "Squat" ? bestSquat : bestDeadlift)
            let target = RankingCalculator.poundsToKilograms(liftMilestone.pounds)
            metric = metricProgress(
                current: current,
                target: target,
                status: MeasurementFormatting.awardWeightProgress(currentKilograms: current, targetKilograms: target, unit: preferredUnit)
            )
        } else if let totalPounds = MeasurementFormatting.totalAwardPounds(for: title) {
            let target = RankingCalculator.poundsToKilograms(totalPounds)
            metric = metricProgress(
                current: totalPowerlifting,
                target: target,
                status: MeasurementFormatting.awardWeightProgress(currentKilograms: totalPowerlifting, targetKilograms: target, unit: preferredUnit)
            )
        } else if let volumeKilograms = MeasurementFormatting.volumeAwardKilograms(for: title) {
            metric = metricProgress(
                current: stats.lifetimeWorkingSetVolume,
                target: volumeKilograms,
                status: MeasurementFormatting.awardWeightProgress(currentKilograms: stats.lifetimeWorkingSetVolume, targetKilograms: volumeKilograms, unit: preferredUnit)
            )
        } else if let streakTarget = parseLeadingValue(from: title), title.contains("Week Workout Streak") {
            metric = metricProgress(current: Double(stats.currentStreak), target: streakTarget, status: "\(stats.currentStreak) / \(Int(streakTarget)) weeks")
        } else if title == "Profile Complete" {
            let profile = appState.currentProfile
            let isComplete = !profile.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !profile.city.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !profile.state.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            metric = metricProgress(current: isComplete ? 1 : 0, target: 1, status: isComplete ? "Profile complete" : "Profile not complete")
        } else if title.contains("Bodyweight") {
            let multiple = parseLeadingValue(from: title) ?? 1
            let target = bodyweightKilograms * multiple
            let current: Double
            switch true {
            case title.contains("Bench"):
                current = bestBench
            case title.contains("Squat"):
                current = bestSquat
            default:
                current = bestDeadlift
            }
            metric = metricProgress(
                current: current,
                target: target,
                status: MeasurementFormatting.awardWeightProgress(currentKilograms: current, targetKilograms: target, unit: preferredUnit)
            )
        } else if title.hasSuffix(" Rival"), let rivalTier = rivalTier(for: title) {
            let currentTier = tierSummary.overallTier == .unranked ? 0 : tierSummary.overallTier.rawValue
            metric = metricProgress(
                current: Double(currentTier),
                target: Double(rivalTier.rawValue),
                status: "\(tierSummary.overallTier.label) / \(rivalTier.label)"
            )
        } else if title.hasPrefix("Global Top"), let target = parseLeadingValue(from: title), let rank = stats.highestGlobalTotalRank {
            metric = metricRankProgress(currentRank: Double(rank), target: target)
        } else if title == "Gym Top 10", let rank = stats.highestGymTotalRank {
            metric = metricRankProgress(currentRank: Double(rank), target: 10)
        } else if title == "Gym Record Holder", let rank = stats.highestGymTotalRank {
            metric = metricRankProgress(currentRank: Double(rank), target: 1)
        } else if title == "Global Number One", let rank = stats.highestGlobalTotalRank {
            metric = metricRankProgress(currentRank: Double(rank), target: 1)
        } else {
            return nil
        }

        guard let metric else { return nil }
        return (achievement, metric.0, "\(Int(metric.0 * 100))%  •  \(metric.1)")
    }

    private func metricProgress(current: Double, target: Double, status: String) -> (Double, String)? {
        guard target > 0 else { return nil }
        let progress = min(1, max(0, current / target))
        return (progress, status)
    }

    private func metricRankProgress(currentRank: Double, target: Double) -> (Double, String)? {
        guard currentRank > 0, target > 0 else { return nil }
        let progress = min(1, target / currentRank)
        return (progress, "\(Int(currentRank)) / \(Int(target))")
    }

    private func parseLeadingValue(from title: String) -> Double? {
        let cleaned = title.replacingOccurrences(of: ",", with: "")
        var collected = ""
        var foundStart = false
        var hasDecimal = false
        for scalar in cleaned.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                foundStart = true
                collected.append(Character(scalar))
            } else if scalar == "." && foundStart {
                if hasDecimal { continue }
                hasDecimal = true
                collected.append(".")
            } else if foundStart {
                break
            }
        }
        return Double(collected)
    }

    private func rivalTier(for title: String) -> StrengthTier? {
        let base = title.replacingOccurrences(of: " Rival", with: "")
        return StrengthTier.allCases.first { $0.label == base && $0 != .unranked }
    }
}

private struct RivalTierShareCard: View {
    let profile: UserProfile
    let summary: StrengthTierSummary
    let preferredUnit: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("LIFT RIVALS")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(3)
                        .foregroundStyle(Color.liftGold)
                    Text(profile.displayName)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                    Text("@\(profile.username)")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.62))
                }
                Spacer()
                Image(systemName: "medal.fill")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(Color.liftGold)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("RIVAL TIER")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.62))
                Text(summary.overallTier.label)
                    .font(.system(size: 58, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 14) {
                ForEach(summary.liftProgress) { lift in
                    HStack(spacing: 14) {
                        Image(systemName: "dumbbell.fill")
                            .foregroundStyle(Color.liftGold)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(lift.exerciseName)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.white)
                            Text(lift.estimatedOneRepMaxKilograms.map {
                                "Est. 1RM \(MeasurementFormatting.formatDisplayedWeight($0, unit: preferredUnit))"
                            } ?? "Not logged")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.58))
                        }
                        Spacer()
                        Text(lift.currentTier.label)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.liftGold)
                    }
                    .padding(16)
                    .background(Color.liftOverlay)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }

            Spacer()
            Text("TRAIN. PROVE. RISE.")
                .font(.system(size: 15, weight: .bold))
                .tracking(2.5)
                .foregroundStyle(Color.white.opacity(0.5))
                .frame(maxWidth: .infinity)
        }
        .padding(42)
        .frame(width: 540, height: 675)
        .background(
            LinearGradient(
                colors: [Color.black, Color(red: 0.08, green: 0.09, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }
}

struct FriendRequestsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var isSearchFocused: Bool
    @State private var directory: (scope: String, requests: [FriendRequest])?
    @State private var searchText = ""
    @State private var lookup: PeopleLookup?
    @State private var isLoading = true
    @State private var directoryRequestID = UUID()
    @State private var isSaving = false
    @State private var loadFailure: (scope: String, message: String)?
    @State private var actionError: (userID: UUID, message: String)?
    @State private var openingProfileID: UUID?
    @State private var selectedProfile: UserProfile?
    @State private var showRequests: Bool

    private struct PeopleLookup {
        enum Phase {
            case loading
            case results([UserProfile])
            case failed(String)
        }

        let id = UUID()
        let scope: String
        let query: String
        var phase: Phase = .loading
    }

    init(showRequests: Bool = true) {
        _showRequests = State(initialValue: showRequests)
    }

    private var scope: String {
        "\(appState.currentProfile.id)|\(appState.remotePresentationGeneration)|\(appState.canPresentRemoteData)"
    }

    private var currentRequests: [FriendRequest] {
        guard let directory, directory.scope == scope else { return [] }
        return directory.requests.filter { !appState.isBlocked($0.userID) }
    }

    private var directoryError: String? {
        loadFailure?.scope == scope ? loadFailure?.message : nil
    }

    private var cleanQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchBinding: Binding<String> {
        Binding(get: { searchText }, set: { value in
            let value = String(value.prefix(100))
            guard value != searchText else { return }
            searchText = value
            lookup = nil
        })
    }

    var body: some View {
        searchContent
            .navigationTitle("Friends")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $selectedProfile) { profile in
                ProfileView(profile: profile, surface: .public, showsDismissButton: false)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
            .onChange(of: appState.currentProfile.id) {
                selectedProfile = nil
                searchText = ""
                lookup = nil
            }
            .onChange(of: scope) { actionError = nil }
            .onChange(of: selectedProfile?.id) { previous, current in
                if previous != nil, current == nil { Task { await load() } }
            }
            .task(id: scope) {
                await load()
            }
            .refreshable { await load() }
    }

    @ViewBuilder
    private var searchContent: some View {
        if #available(iOS 18.0, *) {
            searchableDirectory.searchFocused($isSearchFocused)
        } else {
            searchableDirectory
        }
    }

    private var searchableDirectory: some View {
        directoryList
            .searchable(text: searchBinding, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find lifters")
            .onSubmit(of: .search) { submitSearch() }
            .task(id: lookup?.id) {
                guard let lookup, case .loading = lookup.phase else { return }
                await findPeople(lookup)
            }
    }

    private var directoryList: some View {
        let visible = currentRequests.filter { $0.isAccepted != showRequests }
        return List {
            Picker("Connections", selection: $showRequests) {
                Text("Friends").tag(false)
                Text("Requests").tag(true)
            }
            .pickerStyle(.segmented)
            if let directoryError {
                Section {
                    Text(directoryError).foregroundStyle(Color.liftRed)
                    Button("Retry") { Task { await load() } }
                }
            }
            if appState.canPresentRemoteData {
                if !searchText.isEmpty { searchResults }
                Section(showRequests ? "Requests" : "Friends") {
                    if isLoading && visible.isEmpty {
                        ProgressView("Loading connections…")
                    } else if visible.isEmpty, directoryError == nil {
                        Text(showRequests ? "No pending friend requests." : "Find lifters by name or username to add friends.")
                            .foregroundStyle(Color.liftMuted)
                    }
                    ForEach(visible, content: requestRow)
                }
            } else {
                ProgressView("Loading connections…")
            }
        }
    }

    private var searchResults: some View {
        Section("Find lifters") {
            if let lookup, lookup.scope == scope, lookup.query == cleanQuery {
                switch lookup.phase {
                case .loading:
                    ProgressView("Searching…")
                case .failed(let message):
                    Text(message).foregroundStyle(Color.liftRed)
                    Button("Retry search", action: submitSearch)
                        .accessibilityIdentifier("friends.search.retry")
                case .results(let results):
                    let visible = results.filter { !appState.isBlocked($0.id) }
                    if visible.isEmpty {
                        Text("No lifters found for “\(lookup.query)”.").foregroundStyle(Color.liftMuted)
                            .accessibilityIdentifier("friends.search.empty")
                    } else {
                        ForEach(visible, content: resultRow)
                    }
                }
            } else if cleanQuery.count < 2 {
                Text("Enter at least two characters.").foregroundStyle(Color.liftMuted)
                    .accessibilityIdentifier("friends.search.minimum")
            } else {
                Button("Search for “\(cleanQuery)”", action: submitSearch)
                    .accessibilityIdentifier("friends.search.submit")
            }
        }
    }

    private var rowLayout: AnyLayout {
        textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private func resultRow(_ profile: UserProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            rowLayout {
                profileButton(id: profile.id, name: profile.displayName, username: profile.username)
                if let request = currentRequests.first(where: { $0.userID == profile.id }) {
                    connectionStatus(request)
                } else {
                    Button("Add friend") {
                        Task {
                            await updateConnection(userID: profile.id) {
                                try await appState.accountSocialStore.requestFriendship(userID: profile.id)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSaving || isLoading || directory?.scope != scope || directoryError != nil)
                    .accessibilityLabel("Add \(profile.displayName) as friend")
                    .accessibilityIdentifier("friends.add.\(profile.id.uuidString)")
                }
            }
            actionFeedback(userID: profile.id)
        }
    }

    private func requestRow(_ request: FriendRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            profileButton(id: request.userID, name: request.displayName,
                          username: appState.profileStore.profile(id: request.userID)?.username)
            if !request.isAccepted && request.isIncoming {
                rowLayout {
                    Button("Accept") {
                        Task {
                            await updateConnection(userID: request.userID) {
                                try await appState.accountSocialStore.respondToFriendship(id: request.id, accept: true)
                            }
                        }
                    }
                    Button("Decline", role: .destructive) {
                        Task {
                            await updateConnection(userID: request.userID) {
                                try await appState.accountSocialStore.respondToFriendship(id: request.id, accept: false)
                            }
                        }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isSaving || isLoading || directoryError != nil)
            } else {
                connectionStatus(request)
            }
            actionFeedback(userID: request.userID)
        }
        .padding(.vertical, 4)
    }

    private func profileButton(id: UUID, name: String, username: String?) -> some View {
        Button {
            Task { await openProfile(id) }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).foregroundStyle(Color.liftText)
                    if let username, !username.isEmpty {
                        Text(username.hasPrefix("@") ? username : "@\(username)")
                            .font(.subheadline).foregroundStyle(Color.liftMuted)
                    }
                }
                Spacer(minLength: 4)
                if openingProfileID == id {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.liftMuted)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(openingProfileID != nil)
        .accessibilityHint("Opens public profile")
        .accessibilityIdentifier("friends.profile.\(id.uuidString)")
    }

    private func connectionStatus(_ request: FriendRequest) -> some View {
        Text(request.isAccepted ? "Friends" : request.isIncoming ? "Incoming request" : "Request sent")
            .font(.subheadline)
            .foregroundStyle(Color.liftMuted)
    }

    @ViewBuilder
    private func actionFeedback(userID: UUID) -> some View {
        if let actionError, actionError.userID == userID {
            Text(actionError.message).foregroundStyle(Color.liftRed)
        }
    }

    private func submitSearch() {
        guard appState.canPresentRemoteData, cleanQuery.count >= 2 else { return }
        lookup = PeopleLookup(scope: scope, query: cleanQuery)
        if #available(iOS 18.0, *) { isSearchFocused = false }
    }

    private func findPeople(_ request: PeopleLookup) async {
        guard request.scope == scope, !Task.isCancelled else { return }
        let phase: PeopleLookup.Phase
        do {
            phase = .results(try await appState.findPublicAthletes(matching: request.query))
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(appState.userMessage(error))
        }
        guard lookup?.id == request.id, request.scope == scope, request.query == cleanQuery, !Task.isCancelled else { return }
        lookup?.phase = phase
    }

    private func load() async {
        guard appState.canPresentRemoteData, !Task.isCancelled else { return }
        let requestScope = scope
        let requestID = UUID()
        directoryRequestID = requestID
        isLoading = true
        loadFailure = nil
        defer {
            if directoryRequestID == requestID { isLoading = false }
        }
        do {
            let requests = try await appState.accountSocialStore.friendRequests()
            guard requestScope == scope, directoryRequestID == requestID, !Task.isCancelled else { return }
            directory = (requestScope, requests)
        } catch {
            guard requestScope == scope, directoryRequestID == requestID, !Task.isCancelled else { return }
            loadFailure = (requestScope, appState.userMessage(error))
        }
    }

    private func updateConnection(userID: UUID, action: () async throws -> Void) async {
        guard appState.canPresentRemoteData, !appState.isBlocked(userID), !isSaving else { return }
        let requestScope = scope
        isSaving = true
        actionError = nil
        defer { isSaving = false }
        do {
            try await action()
            guard requestScope == scope else { return }
            await load()
        } catch {
            guard requestScope == scope else { return }
            actionError = (userID, appState.userMessage(error))
        }
    }

    private func openProfile(_ userID: UUID) async {
        guard appState.canPresentRemoteData, !appState.isBlocked(userID), openingProfileID == nil else { return }
        let requestScope = scope
        openingProfileID = userID
        actionError = nil
        defer { openingProfileID = nil }
        do {
            let profile = try await appState.profileStore.publicProfile(userID: userID)
            guard requestScope == scope, !appState.isBlocked(userID), !Task.isCancelled else { return }
            guard let profile else {
                actionError = (userID, "This lifter’s profile is unavailable.")
                return
            }
            selectedProfile = profile
        } catch is CancellationError {
            return
        } catch {
            guard requestScope == scope, !appState.isBlocked(userID), !Task.isCancelled else { return }
            actionError = (userID, appState.userMessage(error))
        }
    }
}
