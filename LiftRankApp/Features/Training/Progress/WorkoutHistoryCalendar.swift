import SwiftUI

struct WorkoutHistoryCalendarDay: Identifiable, Equatable {
    let id: Int
    let date: Date?
    let workoutCount: Int
}

struct WorkoutHistoryCalendarPresentation {
    let workoutCount: Int
    let currentMonth: Date
    let firstBrowsableMonth: Date
    let lastBrowsableMonth: Date
    let dailyVolume: [Date: Double]
    let calendarDays: [WorkoutHistoryCalendarDay]
    let selectedWorkouts: [CompletedWorkout]
    let mostRecentWorkoutDateByMonth: [Date: Date]
}

enum WorkoutHistoryCalendarData {
    static func dailyVolume(
        workouts: [CompletedWorkout], startDate: Date, endDate: Date,
        catalog: [TrainingExerciseCatalogItem], calendar: Calendar = .current
    ) -> [Date: Double] {
        var values: [Date: Double] = [:]
        for workout in workouts where workout.completedAt >= startDate && workout.completedAt <= endDate && !workout.completedWorkingSets.isEmpty {
            let amount = workout.totalVolume(in: .kilograms, catalog: catalog)
            values[calendar.startOfDay(for: workout.completedAt), default: 0] += amount
        }
        return values
    }

    static func workoutStreaks(
        completedWorkoutDates: [Date],
        referenceDate: Date,
        minimumTrainingDaysPerWeek: Int = 3,
        calendar: Calendar = .current
    ) -> (current: Int, longest: Int) {
        guard minimumTrainingDaysPerWeek > 0,
              let currentWeek = calendar.dateInterval(of: .weekOfYear, for: referenceDate) else {
            return (0, 0)
        }

        let trainingDaysByWeek = Dictionary(grouping: completedWorkoutDates.filter { $0 <= referenceDate }) {
            calendar.dateInterval(of: .weekOfYear, for: $0)?.start ?? calendar.startOfDay(for: $0)
        }.mapValues { dates in
            Set(dates.map { calendar.startOfDay(for: $0) }).count
        }
        let qualifyingWeeks = Set(trainingDaysByWeek.compactMap { week, dayCount in
            dayCount >= minimumTrainingDaysPerWeek ? week : nil
        })
        guard !qualifyingWeeks.isEmpty else { return (0, 0) }

        let orderedWeeks = qualifyingWeeks.sorted()
        var longest = 1
        var run = 1
        for index in 1..<orderedWeeks.count {
            let previousWeek = orderedWeeks[index - 1]
            let currentWeek = orderedWeeks[index]
            if calendar.date(byAdding: .weekOfYear, value: 1, to: previousWeek) == currentWeek {
                run += 1
                longest = max(longest, run)
            } else {
                run = 1
            }
        }

        var cursor = qualifyingWeeks.contains(currentWeek.start)
            ? currentWeek.start
            : calendar.date(byAdding: .weekOfYear, value: -1, to: currentWeek.start)
        var current = 0
        while let week = cursor, qualifyingWeeks.contains(week) {
            current += 1
            cursor = calendar.date(byAdding: .weekOfYear, value: -1, to: week)
        }
        return (current, longest)
    }

    static func monthStart(for date: Date, calendar: Calendar = .current) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        guard let firstDay = calendar.date(from: DateComponents(
            year: components.year,
            month: components.month,
            day: 1,
            hour: 12
        )) else {
            return calendar.startOfDay(for: date)
        }
        return calendar.startOfDay(for: firstDay)
    }

    static func days(
        in month: Date,
        workouts: [CompletedWorkout],
        calendar: Calendar = .current
    ) -> [WorkoutHistoryCalendarDay] {
        let counts = Dictionary(grouping: workouts) { calendar.startOfDay(for: $0.completedAt) }
            .mapValues(\.count)
        return days(in: month, workoutCountsByDay: counts, calendar: calendar)
    }

    static func days(
        in month: Date,
        workoutCountsByDay: [Date: Int],
        calendar: Calendar = .current
    ) -> [WorkoutHistoryCalendarDay] {
        let monthStart = monthStart(for: month, calendar: calendar)
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart) else { return [] }
        let weekday = calendar.component(.weekday, from: monthStart)
        let leadingCount = (weekday - calendar.firstWeekday + 7) % 7

        var result = (0..<leadingCount).map {
            WorkoutHistoryCalendarDay(id: 7 + $0, date: nil, workoutCount: 0)
        }
        let monthComponents = calendar.dateComponents([.year, .month], from: monthStart)
        for day in dayRange {
            guard let date = calendar.date(from: DateComponents(
                year: monthComponents.year,
                month: monthComponents.month,
                day: day,
                hour: 12
            )) else { continue }
            result.append(
                WorkoutHistoryCalendarDay(
                    id: 7 + result.count,
                    date: date,
                    workoutCount: workoutCountsByDay[calendar.startOfDay(for: date), default: 0]
                )
            )
        }
        let trailingCount = (7 - (result.count % 7)) % 7
        for _ in 0..<trailingCount {
            result.append(WorkoutHistoryCalendarDay(id: 7 + result.count, date: nil, workoutCount: 0))
        }
        return result
    }

    static func workouts(
        on date: Date?,
        from workouts: [CompletedWorkout],
        calendar: Calendar = .current
    ) -> [CompletedWorkout] {
        guard let date else { return [] }
        return workouts
            .filter { calendar.isDate($0.completedAt, inSameDayAs: date) }
            .sorted { $0.completedAt > $1.completedAt }
    }

    static func weekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard !symbols.isEmpty else { return [] }
        let start = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[start...] + symbols[..<start])
    }
}

struct WorkoutHistoryCalendar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentation: WorkoutHistoryCalendarPresentation
    let unit: UnitSystem
    @Binding var displayedMonth: Date
    @Binding var selectedDate: Date?
    let onSelectWorkout: (CompletedWorkout) -> Void
    let onLogWorkout: (Date) -> Void

    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        let monthStart = WorkoutHistoryCalendarData.monthStart(for: displayedMonth, calendar: calendar)
        let weekdaySymbols = WorkoutHistoryCalendarData.weekdaySymbols(calendar: calendar)
        let monthTitle = Text(LiftTimeFormatter.shortMonthAndYear(monthStart))
            .font(LiftTypography.cardTitle)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Workout calendar")
                        .font(LiftTypography.rowEmphasis)
                    Text("\(presentation.workoutCount) lifetime workouts")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                }
                Spacer()
                if monthStart != presentation.currentMonth {
                    Button("Today") {
                        displayedMonth = presentation.currentMonth
                        selectedDate = calendar.startOfDay(for: .now)
                    }
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftAccentText)
                    .frame(minHeight: 44)
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                monthTitle
            }
            HStack(spacing: 8) {
                monthButton(symbol: "chevron.left", label: "Previous month", disabled: monthStart <= presentation.firstBrowsableMonth) {
                    moveMonth(by: -1)
                }
                if dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                } else {
                    monthTitle
                }
                monthButton(symbol: "chevron.right", label: "Next month", disabled: monthStart >= presentation.lastBrowsableMonth) {
                    moveMonth(by: 1)
                }
            }

            let peakVolume = presentation.dailyVolume.values.max() ?? 0
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.bold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(Color.liftMuted)
                        .frame(maxWidth: .infinity)
                }

                ForEach(presentation.calendarDays) { day in
                    calendarDay(day, peakVolume: peakVolume)
                }
            }
            // Calendar cells reuse stable positional IDs; invalidate the grid when
            // the month changes so leading days (for example September 1–5) cannot
            // retain the previous month's rendered state.
            .id(monthStart)
            Text("Brighter days show more lifting volume this month. A dot marks a logged workout.")
                .font(.caption2).foregroundStyle(Color.liftMuted)

            Divider().overlay(Color.liftOverlay)

            selectedDayHistory(presentation.selectedWorkouts)
        }
        .padding(16)
        .liftSurface(radius: 20)
    }

    private func calendarDay(_ day: WorkoutHistoryCalendarDay, peakVolume: Double) -> some View {
        let isSelected: Bool
        if let date = day.date, let selectedDate {
            isSelected = calendar.isDate(date, inSameDayAs: selectedDate)
        } else {
            isSelected = false
        }
        let isToday = day.date.map(calendar.isDateInToday) ?? false
        let volume = day.date.flatMap { presentation.dailyVolume[calendar.startOfDay(for: $0)] } ?? 0
        let intensity = peakVolume > 0 && volume > 0 ? 0.22 + 0.78 * volume / peakVolume : 0
        let ink = intensity >= 0.55 ? Color.liftOnAccent : Color.liftText
        return Button {
            selectedDate = day.date.map(calendar.startOfDay)
        } label: {
            VStack(spacing: 2) {
                Text(day.date.map { String(calendar.component(.day, from: $0)) } ?? "")
                    .font(.caption.weight(isSelected || day.workoutCount > 0 ? .bold : .medium).monospacedDigit())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .lineLimit(1)
                    .foregroundStyle(day.date == nil ? Color.clear : ink)
                Circle()
                    .fill(day.workoutCount > 0 ? ink : Color.clear)
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity)
            .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 64 : LiftDesign.minimumTouchTarget)
            .background(Color.liftLime.opacity(intensity))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                if isSelected || isToday {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isSelected ? ink : Color.liftMuted, lineWidth: isSelected ? 2 : 1)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(day.date == nil)
        .accessibilityLabel(accessibilityLabel(for: day))
        .accessibilityValue("\(MeasurementFormatting.formatDisplayedWeight(volume, unit: unit)) × reps")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func selectedDayHistory(_ selectedWorkouts: [CompletedWorkout]) -> some View {
        if let selectedDate {
            VStack(alignment: .leading, spacing: 0) {
                Text(LiftTimeFormatter.shortDateNoTime(selectedDate))
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftMuted)
                    .padding(.bottom, 4)

                if !selectedWorkouts.isEmpty {
                    Text("Lifting volume · \(MeasurementFormatting.formatDisplayedWeight(presentation.dailyVolume[calendar.startOfDay(for: selectedDate), default: 0], unit: unit)) × reps")
                        .font(.caption).foregroundStyle(Color.liftMuted)
                }
                if selectedWorkouts.isEmpty {
                    Text("No completed workouts")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                        .padding(.top, 8)
                } else {
                    ForEach(Array(selectedWorkouts.enumerated()), id: \.element.id) { index, workout in
                        Button {
                            onSelectWorkout(workout)
                        } label: {
                            Group {
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(workout.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Color.liftText)
                                            .fixedSize(horizontal: false, vertical: true)
                                        HStack {
                                            Text("\(workout.completedWorkingSets.count) sets • \(LiftTimeFormatter.shortDateCompactTime(workout.completedAt))")
                                                .font(.caption)
                                                .foregroundStyle(Color.liftMuted)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(LiftTypography.compactEmphasis)
                                                .foregroundStyle(Color.liftAccentText)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(workout.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(Color.liftText)
                                                .lineLimit(1)
                                            Text("\(workout.completedWorkingSets.count) sets • \(LiftTimeFormatter.shortDateCompactTime(workout.completedAt))")
                                                .font(.caption)
                                                .foregroundStyle(Color.liftMuted)
                                        }
                                        Spacer()
                                        Text(MeasurementFormatting.shortDurationText(workout.duration))
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .foregroundStyle(Color.liftAccentText)
                                        Image(systemName: "chevron.right")
                                            .font(LiftTypography.compactEmphasis)
                                            .foregroundStyle(Color.liftAccentText)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 88 : 52, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens completed workout details")

                        if index < selectedWorkouts.count - 1 {
                            Divider().overlay(Color.liftOverlay)
                        }
                    }
                }

                Button {
                    onLogWorkout(selectedDate)
                } label: {
                    Label("Log workout for this day", systemImage: "plus.circle.fill")
                        .font(LiftTypography.rowEmphasis)
                        .foregroundStyle(Color.liftAccentText)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(calendar.startOfDay(for: selectedDate) > calendar.startOfDay(for: .now))
                .opacity(calendar.startOfDay(for: selectedDate) > calendar.startOfDay(for: .now) ? 0.45 : 1)
            }
        } else {
            Text("Select a date to review past workouts.")
                .font(.caption)
                .foregroundStyle(Color.liftMuted)
                .padding(.vertical, 4)
        }
    }

    private func moveMonth(by offset: Int) {
        let monthStart = WorkoutHistoryCalendarData.monthStart(for: displayedMonth, calendar: calendar)
        guard let destination = calendar.date(byAdding: .month, value: offset, to: monthStart) else { return }
        let normalized = WorkoutHistoryCalendarData.monthStart(for: destination, calendar: calendar)
        guard normalized >= presentation.firstBrowsableMonth,
              normalized <= presentation.lastBrowsableMonth else { return }
        displayedMonth = normalized
        selectedDate = presentation.mostRecentWorkoutDateByMonth[normalized].map(calendar.startOfDay)
    }

    private func monthButton(
        symbol: String,
        label: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(LiftTypography.compactEmphasis)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.liftMuted.opacity(0.3) : Color.liftMuted)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private func accessibilityLabel(for day: WorkoutHistoryCalendarDay) -> String {
        guard let date = day.date else { return "Empty calendar day" }
        let workoutText = day.workoutCount == 1 ? "1 completed workout" : "\(day.workoutCount) completed workouts"
        return "\(LiftTimeFormatter.shortDateNoTime(date)), \(workoutText)"
    }

}
