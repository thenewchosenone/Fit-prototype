import SwiftUI

enum MuscleWorkloadFilter: String, CaseIterable, Identifiable {
    case logged = "Logged work"
    case noPrimary = "No primary sets"
    case all = "All muscles"

    var id: String { rawValue }
}

extension TrainingTrackerView {
    var muscleProgress: some View {
        let weeks = appState.weeklyWorkingSetsByMuscle()
        return VStack(alignment: .leading, spacing: 18) {
            if let week = weeks.first(where: { $0.weekStart == selectedVolumeWeek }) ?? weeks.last {
                let referenceDate = week.weekStart
                let planned = appState.plannedMuscleWorkload(in: DateInterval(start: week.weekStart, end: week.weekEnd))
                Text("Muscle workload").font(LiftTypography.cardTitle)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 2 : 4)) {
                    ForEach(Array(weeks.enumerated()), id: \.element.weekStart) { index, item in
                        let selected = item.weekStart == referenceDate
                        Button {
                            selectedVolumeWeek = item.weekStart
                        } label: {
                            Text(item.weekStart.formatted(.dateTime.month(.abbreviated).day()))
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: LiftDesign.minimumTouchTarget)
                                .background(selected ? Color.liftAccentText.opacity(0.15) : Color.liftScrim, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .foregroundStyle(selected ? Color.liftAccentText : Color.liftText)
                        .accessibilityLabel("Week of \(item.weekStart.formatted(date: .abbreviated, time: .omitted))")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("tracker.muscle.week.\(weeks.count - index - 1)")
                    }
                }
                if week.hasHistory {
                    muscleWorkloadList(week: week, weeks: weeks)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No working sets logged for this week")
                            .font(LiftTypography.rowEmphasis)
                        Text("Muscle workload uses completed workouts. Earlier weeks stay unknown until history is available.")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                        Button(week.weekEnd <= .now ? "View this week" : "Start a workout") {
                            if week.weekEnd <= .now {
                                selectedVolumeWeek = nil
                            } else {
                                withAnimation(reduceMotion ? nil : .snappy) { segment = .today }
                            }
                        }
                        .font(LiftTypography.rowEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                    }
                    .padding(18)
                    .liftSurface(radius: 20)
                }
                if !planned.isEmpty {
                    LiftCard {
                        DisclosureGroup("Planned primary sets") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(appState.selectedWorkoutPlan?.name ?? "Scheduled plan")
                                    .font(.caption).foregroundStyle(Color.liftMuted)
                                PlannedMuscleWorkloadRows(workload: planned, secondary: week.secondaryCounts)
                            }
                            .padding(.top, 8)
                        }
                    }
                }
                if week.hasHistory { muscleVolumeDetails(referenceDate: referenceDate) }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Muscle progress is temporarily unavailable")
                        .font(LiftTypography.rowEmphasis)
                    Text("Check the workout history sync status above, then try this section again.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                .padding(18)
                .liftSurface(radius: 20)
            }
            trainingRecencySection
            if !appState.strainEntries.isEmpty || !appState.injuryEntries.isEmpty {
                strainAndInjurySection
            }
        }
        .onChange(of: selectedVolumeWeek) {
            showAllMuscleSetRows = false
            showAllMuscleVolumeRows = false
        }
    }

    @ViewBuilder
    private func muscleAttention(referenceDate: Date) -> some View {
        let insights = appState.trainingProgressStore.muscleAttentionInsights(
            referenceDate: referenceDate, includeReferenceWeek: !Calendar.current.isDate(referenceDate, equalTo: .now, toGranularity: .weekOfYear),
            trainingFocus: appState.currentProfile.trainingFocus
        )
        if let first = insights.first {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    Text(first.evidence)
                        .foregroundStyle(Color.liftMuted)
                    Text(first.nextStep)
                    ForEach(Array(insights.dropFirst())) { insight in
                        Text(insight.title).fontWeight(.semibold)
                        Text(insight.evidence)
                        Text(insight.nextStep)
                    }
                    Text("Selected comparisons: quads/hamstrings, biceps/triceps, and front/rear delts. Signals require at least two full logged weeks, at least 8 sets in the higher group, a 6-set difference, and twice as many primary sets. Indirect work is excluded. These describe training emphasis, not muscle size or strength.")
                        .foregroundStyle(Color.liftMuted)
                    Text("These are differences in logged work, not missed program targets. A lower primary-set count alone does not mean you need more training. Review your program and training priorities before changing volume.")
                        .foregroundStyle(Color.liftMuted)
                    Button("Review workout plan") {
                        withAnimation(reduceMotion ? nil : .snappy) { segment = .plans }
                    }
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                .padding(.top, 8)
            } label: {
                Label(first.title, systemImage: "scope")
                    .font(.caption.weight(.semibold))
            }
            .font(.caption)
            .tint(Color.liftAccentText)
            .frame(minHeight: LiftDesign.minimumTouchTarget)
        }
    }

    private func muscleWorkloadList(week: MuscleTrainingWeek, weeks: [MuscleTrainingWeek]) -> some View {
        let muscles = Set(ExerciseMuscleRegion.allCases.map(\.trainingSummaryRegion))
            .filter { muscle in
                muscle != .fullBody || weeks.contains {
                    $0.counts[muscle, default: 0] > 0 || $0.secondaryCounts[muscle, default: 0] > 0
                }
            }
        let noPrimaryCount = muscles.filter { week.counts[$0, default: 0] == 0 }.count
        let rows = muscles.filter { muscle in
            switch muscleWorkloadFilter {
            case .logged: weeks.contains { $0.counts[muscle, default: 0] > 0 || $0.secondaryCounts[muscle, default: 0] > 0 }
            case .noPrimary: week.counts[muscle, default: 0] == 0
            case .all: true
            }
        }.sorted {
            if muscleWorkloadFilter != .all {
                let firstMuscle = $0
                let secondMuscle = $1
                let first = weeks.reduce(0) { $0 + $1.counts[firstMuscle, default: 0] }
                let second = weeks.reduce(0) { $0 + $1.counts[secondMuscle, default: 0] }
                if first != second { return first > second }
            }
            return $0.displayName < $1.displayName
        }
        let peak = max(1, weeks.flatMap { $0.counts.values }.max() ?? 0)
        let comparison = appState.trainingProgressStore.completedMuscleSetComparison(weeks: weeks.filter { $0.weekStart <= week.weekStart })
        let rowLayout = dynamicTypeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 16) {
            Text("\(week.weekStart.formatted(.dateTime.month(.abbreviated).day()))–\(week.weekEnd.addingTimeInterval(-1).formatted(.dateTime.month(.abbreviated).day())) · \(week.weekEnd > .now ? "In progress" : "Completed week")")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(week.completedSetCount.formatted())
                    .font(.largeTitle.weight(.bold).monospacedDigit())
                VStack(alignment: .leading, spacing: 3) {
                    Text("working sets")
                        .font(.subheadline)
                    Text("\(week.trainingDayCount) training day\(week.trainingDayCount == 1 ? "" : "s")")
                        .font(.caption)
                }
                .foregroundStyle(Color.liftMuted)
            }
            .accessibilityElement(children: .combine)
            if !week.hasFullHistory {
                Text("First logged week · earlier days may be untracked")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            Text("Muscle map").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            WeeklyMuscleMap(week: week) { muscle in
                selectedProgressMuscle = MuscleSelection(muscle: muscle, weekStart: week.weekStart)
            }
            Divider()
            rowLayout {
                Text("Primary sets")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Picker("Muscle filter", selection: $muscleWorkloadFilter) {
                        ForEach(MuscleWorkloadFilter.allCases) { filter in
                            Text(filter == .noPrimary ? "No primary sets (\(noPrimaryCount))" : filter.rawValue).tag(filter)
                        }
                    }
                } label: {
                    Label(muscleWorkloadFilter == .noPrimary ? "No primary sets (\(noPrimaryCount))" : muscleWorkloadFilter.rawValue,
                          systemImage: "chevron.up.chevron.down")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                .accessibilityLabel("Muscle filter")
                .accessibilityIdentifier("tracker.muscle.filter")
                .accessibilityValue(muscleWorkloadFilter.rawValue)
                .font(.caption.weight(.semibold))
                .tint(Color.liftAccentText)
            }

            if dynamicTypeSize < .xxxLarge {
                HStack(spacing: 8) {
                    Text("4 weeks")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(weeks, id: \.weekStart) { comparisonWeek in
                        VStack(spacing: 1) {
                            Text(comparisonWeek.weekStart.formatted(.dateTime.month(.abbreviated)))
                            Text(comparisonWeek.weekStart.formatted(.dateTime.day()))
                        }
                        .frame(width: LiftDesign.minimumTouchTarget)
                        .foregroundStyle(comparisonWeek.weekStart == week.weekStart ? Color.liftAccentText : Color.liftMuted)
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.liftMuted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Primary working sets, the last four weeks. Column dates are week starts.")
            }

            if let comparison {
                Text("Set changes: \(comparison.laterWeek.formatted(.dateTime.month(.abbreviated).day())) vs \(comparison.earlierWeek.formatted(.dateTime.month(.abbreviated).day())) · completed weeks")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
            }
            if rows.isEmpty {
                Text("No logged work for this filter. Choose All muscles to review the full list.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            ForEach(Array(rows.prefix(showAllMuscleSetRows ? rows.count : 5))) { muscle in
                let primary = week.counts[muscle, default: 0]
                let secondary = week.secondaryCounts[muscle, default: 0]
                let days = week.trainingDays[muscle, default: 0]
                AnyView(rowLayout {
                    Button {
                        selectedProgressMuscle = MuscleSelection(muscle: muscle, weekStart: week.weekStart)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(muscle.displayName).font(.subheadline.weight(.semibold))
                            VStack(alignment: .leading, spacing: 3) {
                                if primary > 0 {
                                    Text("\(days) day\(days == 1 ? "" : "s")")
                                        .font(.caption2)
                                        .foregroundStyle(Color.liftMuted)
                                }
                                if secondary > 0 {
                                    Text("\(secondary) secondary")
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.liftAccentText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if primary == 0 && secondary == 0 {
                                    Text("No work logged")
                                        .font(.caption2)
                                        .foregroundStyle(Color.liftMuted)
                                }
                            }
                            if let change = comparison?.changes[muscle] {
                                Text("\(change > 0 ? "+" : "")\(change) set\(abs(change) == 1 ? "" : "s")")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.liftMuted)
                                    .accessibilityLabel("Change between the two latest completed weeks: \(change) primary sets")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tracker.muscle.\(muscle.rawValue)")
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Shows contributing exercises for the selected week. Tap an individual weekly bar to open that week instead.")
                    HStack(spacing: 8) {
                        ForEach(weeks, id: \.weekStart) { comparisonWeek in
                            Button {
                                selectedProgressMuscle = MuscleSelection(muscle: muscle, weekStart: comparisonWeek.weekStart)
                            } label: {
                                muscleWeekComparison(week: comparisonWeek, muscle: muscle, peak: peak, isSelected: comparisonWeek.weekStart == week.weekStart)
                                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!comparisonWeek.hasHistory)
                            .accessibilityIdentifier("tracker.muscleWeek.\(muscle.rawValue).\(comparisonWeek.weekStart.timeIntervalSince1970)")
                            .accessibilityHint("Opens the exercises and sets logged for this muscle in this week")
                        }
                    }
                }
                .foregroundStyle(Color.liftText)
                .padding(.vertical, 4))
                if muscle != rows.prefix(showAllMuscleSetRows ? rows.count : 5).last {
                    Divider().overlay(Color.liftOverlay)
                        .accessibilityHidden(true)
                }
            }
            if rows.count > 5 {
                Button(showAllMuscleSetRows ? "Show fewer muscles" : "Show all \(rows.count) muscles") {
                    showAllMuscleSetRows.toggle()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.liftAccentText)
                .frame(minHeight: LiftDesign.minimumTouchTarget)
            }
            AnyView(muscleAttention(referenceDate: week.weekStart))
            if weeks.contains(where: { !$0.hasFullHistory }) {
                Text("— before your first log · * first logged week, partial history")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
            }
            DisclosureGroup("How sets are counted") {
                Text("The selected week is highlighted. Days and secondary sets refer to that week. Set changes compare the two latest full logged weeks.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.top, 4)
                Text("Each completed non-warmup set counts once for every primary muscle listed for its exercise. Secondary sets are shown separately. Upper and lower chest work is combined under Chest. Training days count distinct dates with primary work. Logged work includes any of the four displayed weeks. No primary sets applies to the selected week.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.top, 4)
            }
            .font(.caption.weight(.semibold))
            .tint(Color.liftAccentText)
        }
        .padding(18)
        .liftSurface(radius: 20)
        .onChange(of: muscleWorkloadFilter) { showAllMuscleSetRows = false }
    }

    private func muscleWeekComparison(week: MuscleTrainingWeek, muscle: ExerciseMuscleRegion, peak: Int, isSelected: Bool) -> some View {
        let count = week.counts[muscle, default: 0]
        return VStack(spacing: 4) {
            if dynamicTypeSize >= .xxxLarge {
                Text(week.weekStart.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
            }
            Text(week.hasHistory ? "\(count)\(week.hasFullHistory ? "" : "*")" : "—")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(isSelected ? Color.liftAccentText : Color.liftText)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(Color.liftOverlay)
                if week.hasHistory && count > 0 {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(isSelected ? Color.liftAccentText : Color.liftMuted.opacity(0.5))
                        .frame(height: 28 * Double(count) / Double(peak))
                }
            }
            .frame(width: 18, height: 28)
        }
        .frame(width: dynamicTypeSize >= .xxxLarge ? nil : LiftDesign.minimumTouchTarget)
        .frame(maxWidth: dynamicTypeSize >= .xxxLarge ? .infinity : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(week.weekStart.formatted(.dateTime.month(.abbreviated).day())): \(week.hasHistory ? "\(count) primary set\(count == 1 ? "" : "s")\(week.hasFullHistory ? "" : ", partial first week")" : "no earlier logs, workload unknown")\(isSelected ? ", selected week" : "")")
    }

    private func muscleVolumeDetails(referenceDate: Date) -> some View {
        let totals = appState.weeklyVolumeByBodyPart(referenceDate: referenceDate)
        let total = totals.values.reduce(0, +)
        let groups = totals.filter { $0.value > 0 }.sorted {
            if $0.value == $1.value { return $0.key < $1.key }
            return $0.value > $1.value
        }
        var displayedGroups = Array(groups.prefix(showAllMuscleVolumeRows ? groups.count : 5))
        if !showAllMuscleVolumeRows && groups.count > 5 {
            displayedGroups.append((key: "Other groups", value: groups.dropFirst(5).reduce(0) { $0 + $1.value }))
        }
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(Int(total.rounded()).formatted()) \(appState.currentProfile.preferredUnit.shortLabel) × reps")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text("Share of the selected week’s recorded weight × reps")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
                Text("A smaller share does not mean a muscle is underdeveloped.")
                    .font(.caption2)
                    .foregroundStyle(Color.liftMuted)
                if groups.isEmpty {
                    Text("No measurable volume load this week. Bodyweight-only and timed sets can still appear in your working-set counts.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                ForEach(displayedGroups, id: \.key) { group in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.key).font(.subheadline)
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text((group.value / total).formatted(.percent.precision(.fractionLength(0))))
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color.liftAccentText)
                                Text(Int(group.value.rounded()).formatted())
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.liftMuted)
                            }
                        }
                        GeometryReader { geometry in
                            Capsule().fill(Color.liftOverlay)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.liftAccentText)
                                        .frame(width: geometry.size.width * group.value / max(total, 1))
                                }
                        }
                        .frame(height: 5)
                        .accessibilityHidden(true)
                    }
                }
                if groups.count > 5 {
                    Button(showAllMuscleVolumeRows ? "Show fewer groups" : "Show all \(groups.count) groups") {
                        showAllMuscleVolumeRows.toggle()
                    }
                    .frame(minHeight: LiftDesign.minimumTouchTarget)
                }
                DisclosureGroup("How volume is counted") {
                    Text("Completed non-warmup weight × reps, divided evenly among each exercise’s primary muscles. Each muscle appears once, and the estimated shares add up to the selected week’s total. Percentages show each muscle’s share of volume, not change versus earlier weeks or a measure of muscle development. Bodyweight-only and timed sets are excluded.")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                        .padding(.top, 4)
                }
                .font(.caption.weight(.semibold))
                .tint(Color.liftAccentText)
            }
        } label: {
            Text("Estimated volume by muscle")
                .font(.headline)
        }
        .padding(18)
        .liftSurface(radius: 20)
    }
}

struct WeeklyMuscleMap: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var side: AnatomicalMuscleFigure.Side = .front
    let week: MuscleTrainingWeek
    var onSelect: ((ExerciseMuscleRegion) -> Void)? = nil

    var body: some View {
        let regions = ExerciseMuscleRegion.allCases.filter { $0 != .fullBody }
        let profile = ExerciseMuscleProfile(
            primary: regions.filter { week.counts[$0, default: 0] > 0 },
            secondary: regions.filter { week.counts[$0, default: 0] == 0 && week.secondaryCounts[$0, default: 0] > 0 },
            orientation: .split
        )
        let hasMappedWork = !profile.primary.isEmpty || !profile.secondary.isEmpty
        let accessibilitySummary = [
            profile.primary.isEmpty ? nil : "Primary work in \(profile.primaryDescription).",
            profile.secondary.isEmpty ? nil : "Secondary-only work in \(profile.secondaryDescription)."
        ].compactMap { $0 }.joined(separator: " ")

        VStack(alignment: .leading, spacing: 10) {
            if let onSelect {
                interactiveMap(profile: profile, accessibilitySummary: accessibilitySummary, onSelect: onSelect)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    figure("Front", side: .front, profile: profile)
                    figure("Back", side: .back, profile: profile)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Front and back muscle highlights")
                .accessibilityValue(accessibilitySummary)
                .accessibilityHidden(!hasMappedWork)
            }

            if hasMappedWork {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { legend }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { legend }
                }
            } else {
                Text("No muscle-specific sets in this week’s logs.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }

            if week.counts[.fullBody, default: 0] > 0 || week.secondaryCounts[.fullBody, default: 0] > 0 {
                Text("Full-body sets are grouped separately.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
        }
    }

    private var musclesToShow: [ExerciseMuscleRegion] {
        Set(side.regions.map(\.trainingSummaryRegion))
            .filter { week.counts[$0, default: 0] > 0 || week.secondaryCounts[$0, default: 0] > 0 }
            .sorted { first, second in
                let firstPrimary = week.counts[first, default: 0]
                let secondPrimary = week.counts[second, default: 0]
                if firstPrimary != secondPrimary { return firstPrimary > secondPrimary }
                let firstSecondary = week.secondaryCounts[first, default: 0]
                let secondSecondary = week.secondaryCounts[second, default: 0]
                if firstSecondary != secondSecondary { return firstSecondary > secondSecondary }
                return first.displayName < second.displayName
            }
    }

    private func interactiveMap(profile: ExerciseMuscleProfile, accessibilitySummary: String,
                                onSelect: @escaping (ExerciseMuscleRegion) -> Void) -> some View {
        let muscles = Array(musclesToShow.prefix(4))
        let layout = dynamicTypeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Tap a muscle or set count to see the exercises behind it.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            Picker("Muscle map view", selection: $side) {
                Text("Front").tag(AnatomicalMuscleFigure.Side.front)
                Text("Back").tag(AnatomicalMuscleFigure.Side.back)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("tracker.muscle.map.side")
            layout {
                AnatomicalMuscleFigure(profile: profile, side: side, displayStyle: .hero, onMuscleSelected: onSelect)
                    .frame(width: 128, height: 230)
                    .background {
                        Ellipse()
                            .fill(RadialGradient(colors: [Color.liftLime.opacity(0.12), .clear],
                                                 center: .center, startRadius: 14, endRadius: 90))
                    }
                    .frame(maxWidth: .infinity)
                if !muscles.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(muscles) { muscle in
                            muscleStat(muscle, onSelect: onSelect)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(side == .front ? "Front muscle highlights" : "Back muscle highlights")
            .accessibilityValue(accessibilitySummary)
        }
    }

    private func muscleStat(_ muscle: ExerciseMuscleRegion,
                            onSelect: @escaping (ExerciseMuscleRegion) -> Void) -> some View {
        let primary = week.counts[muscle, default: 0]
        let secondary = week.secondaryCounts[muscle, default: 0]
        return Button {
            onSelect(muscle)
        } label: {
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(muscle.displayName)
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftText)
                    Text(primary > 0 ? "\(primary) primary" : "\(secondary) secondary")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(primary > 0 ? Color.liftAccentText : Color.liftMuted)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.liftMuted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: LiftDesign.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tracker.muscle.map.\(muscle.rawValue)")
        .accessibilityLabel("\(muscle.displayName), \(primary) primary sets, \(secondary) secondary sets")
        .accessibilityHint("Opens contributing exercises for this week")
    }

    private func figure(_ title: String, side: AnatomicalMuscleFigure.Side, profile: ExerciseMuscleProfile) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            AnatomicalMuscleFigure(profile: profile, side: side, displayStyle: .standard)
                .frame(maxHeight: 146)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var legend: some View {
        Label {
            Text("Primary work")
        } icon: {
            Circle()
                .fill(LinearGradient(colors: [.liftLime.opacity(0.75), .liftBlue], startPoint: .top, endPoint: .bottom))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(Color.liftMuted)

        Label {
            Text("Secondary only")
        } icon: {
            Circle().fill(Color.liftGreen.opacity(0.58))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(Color.liftMuted)
    }
}

struct PlannedMuscleWorkloadRows: View {
    let workload: [ExerciseMuscleRegion: PlannedMuscleWorkload]
    var secondary: [ExerciseMuscleRegion: Int] = [:]
    var limit: Int? = nil

    var body: some View {
        let rows = workload.sorted { first, second in
            if first.value.plannedSets != second.value.plannedSets { return first.value.plannedSets > second.value.plannedSets }
            return first.key.displayName < second.key.displayName
        }
        ForEach(Array(rows.prefix(limit ?? rows.count)), id: \.key) { muscle, counts in
            VStack(alignment: .leading, spacing: 3) {
                Text(muscle.displayName).font(.subheadline.weight(.semibold))
                Text("\(counts.completedSets) of \(counts.plannedSets) planned primary sets completed")
                    .font(.subheadline.monospacedDigit())
                let days = counts.trainingDays.count
                let secondaryCount = secondary[muscle, default: 0]
                Text("\(days) training \(days == 1 ? "day" : "days")" + (secondaryCount > 0 ? " · \(secondaryCount) secondary sets" : ""))
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct MuscleTrainingDetailView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedWorkout: CompletedWorkout?
    @State private var showingHistory = false
    @State private var showingStrength = false
    let muscle: ExerciseMuscleRegion
    let referenceDate: Date

    var body: some View {
        let weeks = showingHistory ? appState.weeklyWorkingSetsByMuscle(referenceDate: referenceDate) : []
        let contributions = appState.trainingProgressStore.muscleContributions(
            for: muscle, referenceDate: referenceDate,
            customTrainingExercisesRevision: appState.repository.customTrainingExercisesRevision
        )
        let selectedWeek = Calendar.current.dateInterval(of: .weekOfYear, for: referenceDate)
        let peak = max(1, weeks.map { $0.counts[muscle, default: 0] }.max() ?? 0)
        let primaryCount = contributions.filter(\.isPrimary).reduce(0) { $0 + $1.sets.count }
        let secondaryCount = contributions.filter { !$0.isPrimary }.reduce(0) { $0 + $1.sets.count }
        return NavigationStack {
            AppBackground {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if let selectedWeek {
                            Text("\(selectedWeek.start.formatted(.dateTime.month(.abbreviated).day()))–\(selectedWeek.end.addingTimeInterval(-1).formatted(.dateTime.month(.abbreviated).day().year()))")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.liftAccentText)
                                .accessibilityIdentifier("tracker.muscleDetail.week")
                        }
                        if !contributions.isEmpty {
                            let layout = dynamicTypeSize >= .xxxLarge
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                            layout {
                                workloadValue(primaryCount, title: "Primary sets")
                                workloadValue(secondaryCount, title: "Secondary sets")
                            }
                        }
                        Text("Contributing exercises")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        if contributions.isEmpty {
                            Text("No logged primary or secondary work for this muscle in the selected week.")
                                .font(.subheadline)
                                .foregroundStyle(Color.liftMuted)
                        }
                        if let selectedWeek, contributions.contains(where: { $0.isPrimary && $0.trackingKind == .weightReps }) {
                            DisclosureGroup("Estimated strength by exercise", isExpanded: $showingStrength) {
                                if showingStrength {
                                    strengthEvidence(week: selectedWeek, contributions: contributions)
                                        .padding(.top, 10)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .tint(Color.liftAccentText)
                            .padding(14)
                            .liftSurface(radius: 12)
                            .accessibilityIdentifier("tracker.muscleDetail.strength")
                        }
                        ForEach(contributions) { contribution in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(contribution.exercise.exerciseName)
                                    .font(LiftTypography.rowEmphasis)
                                Text("\(contribution.sets.count) \(contribution.isPrimary ? "primary" : "secondary") set\(contribution.sets.count == 1 ? "" : "s") · \(contribution.workout.completedAt.formatted(.dateTime.month(.abbreviated).day().year().hour().minute()))")
                                    .font(.caption)
                                    .foregroundStyle(Color.liftMuted)
                                ForEach(contribution.sets) { set in
                                    HStack {
                                        Text("Set \(set.setNumber)")
                                        Spacer()
                                        Text(MeasurementFormatting.workoutSetText(set: set, trackingKind: contribution.trackingKind, preferredUnit: appState.currentProfile.preferredUnit))
                                            .monospacedDigit()
                                    }
                                    .font(.caption)
                                }
                                Button {
                                    selectedWorkout = contribution.workout
                                } label: {
                                    Label("Open workout · \(contribution.workout.name)", systemImage: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .frame(minHeight: LiftDesign.minimumTouchTarget)
                                }
                                .foregroundStyle(Color.liftAccentText)
                            }
                            .padding(14)
                            .liftSurface(radius: 12)
                        }
                        DisclosureGroup("Four-week workload", isExpanded: $showingHistory) {
                            if showingHistory {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(weeks, id: \.weekStart) { week in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("\(week.weekStart.formatted(.dateTime.month(.abbreviated).day()))–\(week.weekEnd.addingTimeInterval(-1).formatted(.dateTime.month(.abbreviated).day()))")
                                                .font(.subheadline.weight(.semibold))
                                            Text(historyText(week))
                                                .font(.caption)
                                                .foregroundStyle(Color.liftMuted)
                                            if week.hasHistory {
                                                GeometryReader { geometry in
                                                    Capsule().fill(Color.liftOverlay)
                                                        .overlay(alignment: .leading) {
                                                            Capsule().fill(Color.liftAccentText)
                                                                .frame(width: geometry.size.width * Double(week.counts[muscle, default: 0]) / Double(peak))
                                                        }
                                                }
                                                .frame(height: 5)
                                                .accessibilityHidden(true)
                                            }
                                        }
                                    }
                                }
                                .padding(.top, 12)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .tint(Color.liftAccentText)
                        .padding(14)
                        .liftSurface(radius: 12)
                    }
                    .padding(16)
                }
            }
            .navigationTitle(muscle.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) }
            }
            .sheet(item: $selectedWorkout) { workout in
                CompletedWorkoutDetailView(workout: workout)
                    .environmentObject(appState)
            }
        }
    }

    private func workloadValue(_ count: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(count.formatted())
                .font(.title2.weight(.bold).monospacedDigit())
            Text(title)
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func strengthEvidence(week: DateInterval, contributions: [MuscleTrainingContribution]) -> some View {
        let calendar = Calendar.current
        let historyStart = calendar.date(byAdding: .day, value: -28, to: week.start) ?? week.start
        let history = appState.trainingProgressStore.exercisePerformances(
            since: historyStart, through: min(.now, week.end)
        )
        let unit = appState.currentProfile.preferredUnit
        var seen = Set<String>()
        let latestLifts = contributions.compactMap { contribution -> (MuscleTrainingContribution, Double)? in
            guard contribution.isPrimary, contribution.trackingKind == .weightReps,
                  let performance = history[contribution.exercise.exerciseID]?.first(where: {
                      $0.workout.id == contribution.workout.id && $0.exercise.id == contribution.exercise.id
                  }),
                  let estimate = performance.estimatedOneRepMaxKilograms, estimate.isFinite,
                  seen.insert(contribution.exercise.exerciseID).inserted else { return nil }
            return (contribution, estimate)
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Latest estimated one-rep max for each primary exercise this week, from working sets of 1–10 reps.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
            if latestLifts.isEmpty {
                Text("Log a completed working set of 1–10 reps with weight to see an estimate.")
                    .font(.caption)
                    .foregroundStyle(Color.liftMuted)
            }
            ForEach(latestLifts, id: \.0.id) { lift in
                let contribution = lift.0
                let exercise = contribution.exercise
                let usesMachine = MachineLoadType.applies(to: exercise.equipment, trackingType: contribution.trackingKind.rawValue)
                let day = calendar.startOfDay(for: contribution.workout.completedAt)
                let previousEstimate = usesMachine ? nil : history[exercise.exerciseID]?.reversed().lazy
                    .filter { $0.workout.completedAt < day && $0.exercise.equipment == exercise.equipment }
                    .compactMap(\.estimatedOneRepMaxKilograms)
                    .first(where: \.isFinite)
                VStack(alignment: .leading, spacing: 4) {
                    Text(exercise.exerciseName).font(LiftTypography.rowEmphasis)
                    Text(MeasurementFormatting.formatDisplayedWeight(lift.1, unit: unit))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.liftAccentText)
                        .accessibilityLabel("Estimated one-rep max, \(MeasurementFormatting.formatDisplayedWeight(lift.1, unit: unit))")
                    if let previousEstimate {
                        let change = lift.1 - previousEstimate
                        let sign = change > 0 ? "+" : change < 0 ? "−" : ""
                        Text("\(sign)\(MeasurementFormatting.formatDisplayedWeight(abs(change), unit: unit)) vs previous logged day")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                    }
                    if usesMachine, let setup = exercise.machineLoadType {
                        Text(setup.rawValue).font(.caption).foregroundStyle(Color.liftMuted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func historyText(_ week: MuscleTrainingWeek) -> String {
        guard week.hasHistory else { return "No earlier logs · workload unknown" }
        let secondary = week.secondaryCounts[muscle, default: 0]
        let days = week.trainingDays[muscle, default: 0]
        let counts = "\(week.counts[muscle, default: 0]) primary · \(secondary) secondary set\(secondary == 1 ? "" : "s") · \(days) day\(days == 1 ? "" : "s")"
        if week.weekEnd > .now {
            return "\(counts) · In progress\(week.hasFullHistory ? "" : " · First logged week")"
        }
        if !week.hasFullHistory { return "\(counts) · First logged week (partial history)" }
        return counts
    }
}
