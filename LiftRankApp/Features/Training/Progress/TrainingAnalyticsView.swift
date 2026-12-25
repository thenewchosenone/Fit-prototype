import SwiftUI
import Charts

struct TrainingWindow {
    struct Week: Identifiable {
        var id: Date { start }
        let start: Date
        let end: Date
        let partial: Bool
        var sessions = 0
        var sets = 0
        var volume = 0.0
        var trainingDays = Set<Date>()
    }

    let interval: DateInterval
    let days: Int
    var weeks: [Week] = []
    var direct: [String: Int] = [:]
    var supporting: [String: Int] = [:]
    var previousDirect: [String: Int] = [:]
    var previousSessions = 0
    var previousDays = Set<Date>()
    var previousSets = 0
    var exerciseIDs = Set<String>()
    var duration: TimeInterval = 0
    var sessions: Int { weeks.reduce(0) { $0 + $1.sessions } }
    var sets: Int { weeks.reduce(0) { $0 + $1.sets } }
    var volume: Double { weeks.reduce(0) { $0 + $1.volume } }
    var trainingDays: Int { weeks.reduce(0) { $0 + $1.trainingDays.count } }

    init(from start: Date, through end: Date, workouts: [CompletedWorkout], catalog: [TrainingExerciseCatalogItem],
         calendar: Calendar = .current, now: Date = .now) {
        // Match the dashboard's broad groups, counting each working set once per group.
        func group(_ region: ExerciseMuscleRegion) -> String {
            switch region {
            case .lats, .upperBack, .spinalErectors, .traps: "Back"
            case .frontDelts, .sideDelts, .rearDelts: "Shoulders"
            case .abs, .obliques: "Core"
            default: region.trainingSummaryRegion.displayName
            }
        }
        var cal = calendar
        cal.firstWeekday = 2
        let last = min(end, now)
        let first = cal.startOfDay(for: min(start, last))
        let next = cal.dateInterval(of: .day, for: last)!.end
        interval = DateInterval(start: first, end: next)
        days = cal.dateComponents([.day], from: first, to: next).day ?? 1
        let prior = cal.date(byAdding: .day, value: -days, to: first)!
        var cursor = first
        var indices: [Date: Int] = [:]
        while cursor < next {
            let bounds = cal.dateInterval(of: .weekOfYear, for: cursor)!
            let stop = min(bounds.end, next)
            indices[bounds.start] = weeks.count
            weeks.append(Week(start: cursor, end: cal.date(byAdding: .day, value: -1, to: stop)!,
                              partial: cursor != bounds.start || stop < bounds.end || stop > now))
            cursor = stop
        }
        for workout in workouts where workout.completedAt >= prior && workout.completedAt <= last {
            let working = workout.completedWorkingSets
            guard !working.isEmpty else { continue }
            let current = workout.completedAt >= first
            if current {
                let monday = cal.dateInterval(of: .weekOfYear, for: workout.completedAt)!.start
                guard let i = indices[monday] else { continue }
                weeks[i].sessions += 1
                weeks[i].volume += workout.totalVolume(in: .kilograms, catalog: catalog)
                weeks[i].sets += working.count
                weeks[i].trainingDays.insert(cal.startOfDay(for: workout.completedAt))
                duration += workout.duration
            } else {
                previousSessions += 1
                previousDays.insert(cal.startOfDay(for: workout.completedAt))
                previousSets += working.count
            }
            let logged = Dictionary(grouping: working, by: \.prescriptionID)
            for exercise in workout.exercises {
                guard let count = logged[exercise.id]?.count else { continue }
                if current { exerciseIDs.insert(exercise.exerciseID) }
                let profile = exercise.muscleProfile ?? catalog.first { $0.id == exercise.exerciseID }?.muscleProfile
                    ?? ExerciseMuscleProfileResolver.profile(name: exercise.exerciseName, bodyPart: exercise.bodyPart)
                let primary = Set(profile.primary.map(group))
                for muscle in primary {
                    if current { direct[muscle, default: 0] += count }
                    else { previousDirect[muscle, default: 0] += count }
                }
                if current {
                    for muscle in Set(profile.secondary.map(group)).subtracting(primary) {
                        supporting[muscle, default: 0] += count
                    }
                }
            }
        }
    }
}

struct TrainingAnalyticsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var range = 84
    @State private var from = Calendar.current.date(byAdding: .day, value: -27, to: .now)!
    @State private var through = Date.now
    var overviewDays: Int?
    private var unit: UnitSystem { appState.currentProfile.preferredUnit }

    var body: some View {
        let calendar = Calendar.current
        let now = Date.now
        let days = overviewDays ?? range
        let start = days == 0 ? from : calendar.date(byAdding: .day, value: 1 - days, to: now)!
        let end = days == 0 ? min(now, calendar.dateInterval(of: .day, for: through)!.end.addingTimeInterval(-0.001)) : now
        let window = TrainingWindow(from: start, through: end, workouts: appState.completedWorkouts,
                                    catalog: appState.trainingExerciseLibrary, now: now)
        if overviewDays != nil {
            VStack(alignment: .leading, spacing: 10) {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
                    Text("Last \(days) days").font(LiftTypography.cardTitle)
                        .accessibilityIdentifier("tracker.progress.trainingSummary")
                    if !typeSize.isAccessibilitySize { Spacer() }
                    NavigationLink {
                        TrainingAnalyticsView()
                    } label: {
                        Label("Analytics", systemImage: "chart.bar.xaxis").font(.subheadline.bold()).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("progress.analytics")
                }
                activity(window)
                WeeklyVolumeChart(window: window, unit: unit, volume: volume, reading: reading)
            }
        } else {
            AppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Picker("Date range", selection: $range) {
                            Text("4W").tag(28)
                            Text("12W").tag(84)
                            Text("24W").tag(168)
                            Text("Custom").tag(0)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("analytics.range")
                        if range == 0 {
                            let oldestWorkout = appState.completedWorkouts.map(\.completedAt).min() ?? from
                            let earliest = min(oldestWorkout, appState.currentUserLifts.map(\.performedAt).min() ?? from)
                            DatePicker("Start", selection: $from, in: min(earliest, from)...through, displayedComponents: .date)
                            DatePicker("End", selection: $through, in: from...now, displayedComponents: .date)
                        }
                        Text("\(start.formatted(date: .abbreviated, time: .omitted)) – \(end.formatted(date: .abbreviated, time: .omitted))")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.liftMuted)
                        activity(window)
                        WeeklyVolumeChart(window: window, unit: unit, volume: volume, reading: reading)
                        DisclosureGroup("Weekly breakdown") {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(window.weeks.reversed()) { week in
                                    Divider()
                                    Text(reading(week)).font(.subheadline).monospacedDigit()
                                }
                            }
                        }.accessibilityIdentifier("analytics.breakdown")
                        Text("Monday through Sunday. Short weeks and the current week are partial. Volume counts weight × reps on completed working sets. Warm-ups, assisted, timed and bodyweight-only sets are excluded.")
                            .font(.caption).foregroundStyle(Color.liftMuted)
                        strengthChanges(window, through: end)
                        if window.sessions > 0 {
                            muscleBalance(window)
                        }
                    }
                    .padding(LiftDesign.screenHorizontalPadding)
                    .padding(.bottom, 70)
                }
            }
            .navigationTitle("Training analytics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
        }
    }

    private func volume(_ kg: Double) -> String {
        let amount = MeasurementFormatting.displayWeight(kg, unit: unit)
        return "\(amount.formatted(.number.precision(.fractionLength(0)))) \(unit.shortLabel)"
    }

    private func activity(_ window: TrainingWindow) -> some View {
        let change = window.sessions - window.previousSessions
        let minutes = window.sessions == 0 ? "—" : "\(Int((window.duration / 60 / Double(window.sessions)).rounded())) min"
        return VStack(alignment: .leading, spacing: 12) {
            Text("Training volume").font(.caption).foregroundStyle(Color.liftMuted)
                .accessibilityIdentifier("tracker.progress.summary")
            Text(volume(window.volume)).font(.title.bold().monospacedDigit())
                .accessibilityLabel("Training volume, \(volume(window.volume))")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: typeSize.isAccessibilitySize ? 1 : 2),
                      alignment: .leading, spacing: 12) {
                metric("Workouts", window.sessions.formatted(), "\(window.trainingDays) days · \(window.exerciseIDs.count) exercises")
                metric("Working sets", window.sets.formatted(), window.sessions > 0 ? "\(decimal(Double(window.sets) / Double(window.sessions))) per workout" : "No sessions")
                if overviewDays == nil {
                    metric("Avg. workout", minutes, "\(MeasurementFormatting.shortDurationText(window.duration)) total")
                    let records = WorkoutPRDetector.completedRecordCount(workouts: appState.completedWorkouts, existingLifts: appState.currentUserLifts, countingIn: window.interval)
                    metric("Personal records", records.formatted(), "Includes first marks")
                }
            }
            if window.previousSessions > 0 {
                let days = window.trainingDays - window.previousDays.count
                let sets = window.sets - window.previousSets
                Text("\(signed(change)) workouts, \(signed(days)) days trained, \(signed(sets)) sets vs prior \(window.days) days")
                    .font(.caption).foregroundStyle(Color.liftMuted)
            }
        }
    }

    private func signed(_ count: Int) -> String {
        count.formatted(.number.sign(strategy: .always(includingZero: false)))
    }

    private func metric(_ title: String, _ number: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Color.liftMuted)
            Text(number).font(.title3.bold().monospacedDigit())
            Text(note).font(.caption).foregroundStyle(Color.liftMuted)
        }.accessibilityElement(children: .combine)
    }

    private func reading(_ week: TrainingWindow.Week) -> String {
        let dates = "\(week.start.formatted(.dateTime.month().day())) – \(week.end.formatted(.dateTime.month().day()))"
        return "\(dates)\(week.partial ? " · Partial week" : "")\n\(volume(week.volume)) · \(week.sessions) workouts · \(week.sets) sets"
    }

    private struct WeeklyVolumeChart: View {
        let window: TrainingWindow
        let unit: UnitSystem
        let volume: (Double) -> String
        let reading: (TrainingWindow.Week) -> String
        @State private var selectedWeek: String?

        var body: some View {
            let weeks = window.weeks
            let average = weeks.reduce(0) { $0 + $1.volume } / Double(max(1, weeks.count))
            let selected = selectedWeek.flatMap { Int($0) }.flatMap { weeks.indices.contains($0) ? weeks[$0] : nil } ?? weeks.last
            let ticks = Set([0, weeks.count / 2, weeks.count - 1]).sorted().map { String($0) }
            VStack(alignment: .leading, spacing: 8) {
                Text("Weekly training volume").font(.headline)
                Text("\(volume(average)) / week · Mon–Sun, including partial weeks")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.liftMuted)
                if let selected, window.sessions > 0 {
                    Chart {
                        ForEach(weeks.indices, id: \.self) { index in
                            let week = weeks[index]
                            BarMark(x: .value("Week", String(index)), y: .value(unit.shortLabel, MeasurementFormatting.displayWeight(week.volume, unit: unit)), width: .ratio(0.68))
                                .foregroundStyle(Color.liftAccentText.opacity(week.id == selected.id ? 1 : 0.55))
                                .cornerRadius(5)
                                .accessibilityLabel(reading(week))
                        }
                        RuleMark(y: .value("Average", MeasurementFormatting.displayWeight(average, unit: unit)))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(Color.liftMuted)
                    }
                    .chartXAxis {
                        AxisMarks(values: ticks) { value in
                            if let key = value.as(String.self), let index = Int(key), weeks.indices.contains(index) {
                                AxisValueLabel(anchor: index == 0 ? .topLeading : index == weeks.count - 1 ? .topTrailing : .top) {
                                    Text(weeks[index].start, format: .dateTime.month(.abbreviated).day()).fixedSize()
                                }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine()
                            if let amount = value.as(Double.self) {
                                AxisValueLabel { Text(amount, format: .number.notation(.compactName)) }
                            }
                        }
                    }
                    .chartXSelection(value: $selectedWeek)
                    .chartGesture { proxy in
                        SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
                    }
                    .frame(height: 124)
                    .accessibilityIdentifier("analytics.volumeChart")
                    .onChange(of: window.interval) { selectedWeek = nil }
                    Text(reading(selected)).font(.caption.monospacedDigit()).foregroundStyle(Color.liftMuted)
                        .accessibilityIdentifier("analytics.week")
                } else {
                    Text("No completed workouts in these dates.").font(.subheadline).foregroundStyle(Color.liftMuted)
                }
            }
        }
    }

    private func decimal(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...1))) }

    private func weight(_ kg: Double) -> String {
        MeasurementFormatting.formatDisplayedWeight(kg, unit: unit)
    }

    @ViewBuilder private func strengthChanges(_ window: TrainingWindow, through end: Date) -> some View {
        let series = appState.trainingProgressStore.tierHistory(days: window.days, submissions: appState.currentUserLifts, through: end)
        let lifts = appState.strengthTierSummary.liftProgress.filter { series[$0.id]?.isEmpty == false }
        if !lifts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Estimated 1RM").font(LiftTypography.sectionTitle)
                Text("First and latest daily best from workouts and submitted lifts. Deadlift combines both styles.").font(.caption).foregroundStyle(Color.liftMuted)
                ForEach(lifts) { lift in
                    if let points = series[lift.id], let first = points.first, let last = points.last {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(lift.exerciseName).font(LiftTypography.rowEmphasis)
                            if points.count > 1 {
                                Text("\(weight(first.kg)) → \(weight(last.kg))  ·  \(last.kg > first.kg ? "+" : "")\(weight(last.kg - first.kg))")
                            } else {
                                Text("\(weight(last.kg)) · One training day")
                            }
                        }.font(.subheadline).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    @ViewBuilder private func balance(_ left: String, _ a: Int, _ right: String, _ b: Int) -> some View {
        if a + b > 0 {
            let percent = Int((100 * Double(a) / Double(a + b)).rounded())
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(left) \(percent)%")
                    Spacer()
                    Text("\(right) \(100 - percent)%")
                }.font(.subheadline.weight(.medium))
                ProgressView(value: Double(a), total: Double(a + b)).tint(Color.liftControlTint)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func muscleBalance(_ window: TrainingWindow) -> some View {
        let groups = Set(window.direct.keys).union(window.supporting.keys).union(window.previousDirect.keys)
            .sorted { lhs, rhs in
                let a = window.direct[lhs, default: 0]
                let b = window.direct[rhs, default: 0]
                return a == b ? lhs < rhs : a > b
            }
        func total(_ names: [String]) -> Int { names.reduce(0) { $0 + window.direct[$1, default: 0] } }
        let push = total(["Chest", "Shoulders", "Triceps"])
        let pull = total(["Back", "Biceps", "Forearms"])
        let factor = 7.0 / Double(window.days)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Weekly sets by muscle").font(LiftTypography.sectionTitle)
            Text("Average per seven days. Change compares direct sets with the previous \(window.days) days.")
                .font(.caption).foregroundStyle(Color.liftMuted)
            balance("Upper", push + pull + total(["Neck"]), "Lower", total(["Quads", "Hamstrings", "Glutes", "Calves", "Adductors"]))
            balance("Push", push, "Pull", pull)
            balance("Front", total(["Chest", "Quads", "Core", "Biceps", "Shoulders"]), "Back", total(["Back", "Glutes", "Hamstrings", "Calves", "Triceps"]))
            ForEach(groups, id: \.self) { muscle in
                let count = window.direct[muscle, default: 0]
                let change = count - window.previousDirect[muscle, default: 0]
                let secondary = window.supporting[muscle, default: 0]
                VStack(alignment: .leading, spacing: 3) {
                    Text(muscle).font(LiftTypography.rowEmphasis)
                    Text("\(decimal(Double(count) * factor)) direct · \(decimal(Double(secondary) * factor)) supporting")
                        .font(.subheadline)
                    if window.previousSessions > 0 {
                        Text("\(change > 0 ? "+" : "")\(decimal(Double(change) * factor)) direct / week")
                            .font(.caption).foregroundStyle(change > 0 ? Color.liftAccentText : Color.liftMuted)
                    }
                }.accessibilityElement(children: .combine)
            }
        }
    }
}
