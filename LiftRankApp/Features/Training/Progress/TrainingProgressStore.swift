import Foundation
@MainActor
final class TrainingProgressStore {
    private let repository: any TrainingProgressRepository
    private let calendar: Calendar
    private var cachedUserID: UUID
    private var cachedStrengthTierSummary: StrengthTierSummary?
    private var cachedStrengthBodyweight: Double?
    private var cachedStrengthTierSignature: StrengthTierSignature?
    private var cachedWorkoutStreak: Int?
    private var cachedWorkoutStreakSignature: WorkoutStreakSignature?
    private var cachedHomeWeeklySummary: HomeWeeklySummary?
    private var cachedHomeWeeklySummarySignature: HomeWeeklySummarySignature?
    private var cachedWeeklyVolumeByBodyPart: [String: Double]?
    private var cachedWeeklyVolumeByBodyPartSignature: WeeklyVolumeByBodyPartSignature?
    private var cachedWeeklyWorkingSetsByMuscle: [MuscleTrainingWeek]?
    private var cachedWeeklyWorkingSetsByMuscleSignature: WeeklyWorkingSetsByMuscleSignature?
    private var cachedMuscleContributions: [MuscleTrainingContribution]?
    private var cachedMuscleContributionsSignature: MuscleContributionsSignature?
    private var cachedExerciseHistory: [ExerciseHistoryEntry]?
    private var cachedExerciseHistorySignature: ExerciseHistorySignature?
    private var cachedExerciseProgressPoints: [ExerciseProgressPoint]?
    private var cachedExerciseProgressPointsSignature: ExerciseProgressPointsSignature?
    private var cachedExerciseRecords: [String: (signature: ExerciseHistorySignature, records: ExerciseRecords)] = [:]
    private var cachedProgressExerciseOptions: [TrainingExerciseCatalogItem]?
    private var cachedProgressExerciseOptionsSignature: ProgressExerciseOptionsSignature?
    private var cachedPreviousComparableWorkout: CompletedWorkout?
    private var cachedPreviousComparableWorkoutSignature: PreviousComparableWorkoutSignature?
    private var cachedPlateauInsights: [PlateauInsight]?
    private var cachedPlateauInsightsSignature: WorkoutHistorySignature?
    private var cachedPlateauReferenceDate: Date?
    private var cachedPlateauProgramRevision: Int?
    private var cachedRecentStrengthTrends: [ExerciseStrengthTrend]?
    private var cachedRecentStrengthRevision: Int?
    private var cachedRecentStrengthProgramRevision: Int?
    private var cachedRecentStrengthDate: Date?
    private var cachedRecoverySummaries: [TrainingRecoverySummary]?
    private var cachedRecoverySummariesSignature: RecoverySummariesSignature?
    private var cachedMuscleFatigueScores: [(muscle: ExerciseMuscleRegion, score: Double)]?
    private var cachedMuscleFatigueScoresSignature: RecoverySummariesSignature?
    private var cachedWeekCompletion: Double?
    private var cachedWeekCompletionSignature: WeekCompletionSignature?
    private var cachedWorkoutHistoryIndex: WorkoutHistoryIndex?
    private var cachedWorkoutHistoryRevision: Int?
    private var cachedWorkoutHistoryPresentation: WorkoutHistoryCalendarPresentation?
    private var cachedWorkoutHistoryPresentationSignature: WorkoutHistoryPresentationSignature?
    private var cachedCompletedWorkoutPresentation: CompletedWorkoutPresentation?
    private var cachedCompletedWorkoutPresentationSignature: CompletedWorkoutPresentationSignature?

    init(
        repository: any TrainingProgressRepository,
        calendar: Calendar = .current
    ) {
        self.repository = repository
        self.calendar = calendar
        self.cachedUserID = repository.currentProfile.id
    }

    var completedWorkouts: [CompletedWorkout] { repository.completedWorkouts }

    func previousComparableWorkout(sessionID: UUID, workoutName: String) -> CompletedWorkout? {
        resetAccountScopedEntriesIfNeeded()
        let signature = PreviousComparableWorkoutSignature(
            accountID: repository.currentProfile.id,
            sessionID: sessionID,
            workoutName: workoutName,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if cachedPreviousComparableWorkoutSignature == signature {
            return cachedPreviousComparableWorkout
        }
        let workout = repository.completedWorkouts.first {
            $0.sourceSessionID == sessionID || $0.name == workoutName
        }
        cachedPreviousComparableWorkout = workout
        cachedPreviousComparableWorkoutSignature = signature
        return workout
    }

    func previousComparableWorkout(before workout: CompletedWorkout) -> CompletedWorkout? {
        repository.completedWorkouts.filter {
            $0.id != workout.id && $0.completedAt < workout.completedAt &&
                (($0.sourceSessionID != nil && $0.sourceSessionID == workout.sourceSessionID) || $0.name == workout.name)
        }.max { $0.completedAt < $1.completedAt }
    }

    func progressExerciseOptions(
        catalog: [TrainingExerciseCatalogItem],
        customTrainingExercisesRevision: Int
    ) -> [TrainingExerciseCatalogItem] {
        resetAccountScopedEntriesIfNeeded()
        let signature = ProgressExerciseOptionsSignature(
            accountID: repository.currentProfile.id,
            customTrainingExercisesRevision: customTrainingExercisesRevision
        )
        if let cachedProgressExerciseOptions,
           cachedProgressExerciseOptionsSignature == signature {
            return cachedProgressExerciseOptions
        }
        let options = catalog
            .filter { ExerciseTrackingKind($0.trackingType) == .weightReps }
            .sorted { $0.name < $1.name }
        cachedProgressExerciseOptions = options
        cachedProgressExerciseOptionsSignature = signature
        return options
    }

    var strengthTierSummary: StrengthTierSummary {
        strengthTierSummary(including: [])
    }

    func strengthTierSummary(including additionalPerformances: [StrengthLiftPerformance]) -> StrengthTierSummary {
        let signature = StrengthTierSignature(
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            profile: repository.currentProfile,
            additionalPerformances: additionalPerformances
        )
        if let cachedStrengthTierSummary, cachedStrengthTierSignature == signature,
           cachedStrengthBodyweight == strengthBodyweightPounds() {
            return cachedStrengthTierSummary
        }
        let summary = calculateStrengthTierSummary(including: additionalPerformances)
        cachedStrengthTierSignature = signature
        cachedStrengthBodyweight = strengthBodyweightPounds()
        cachedStrengthTierSummary = summary
        return summary
    }

    private func calculateStrengthTierSummary(including additionalPerformances: [StrengthLiftPerformance]) -> StrengthTierSummary {
        let performances = RankingCalculator.strengthPerformances(from: repository.completedWorkouts) + additionalPerformances
        return RankingCalculator.strengthTierSummary(
            performances: performances,
            bodyweightKilograms: RankingCalculator.poundsToKilograms(strengthBodyweightPounds()),
            sexCategory: repository.currentProfile.sexCategory
        )
    }
    func strengthBodyweightPounds(referenceDate: Date = .now) -> Double {
        repository.bodyweightEntries
            .filter { $0.targetDate <= referenceDate && ($0.actual.map { $0.isFinite && $0 > 0 } ?? false) }
            .max { $0.targetDate < $1.targetDate }?.actual ?? repository.currentProfile.bodyweightPounds
    }

    var bodyweightEntries: [BodyweightEntry] {
        resetAccountScopedEntriesIfNeeded()
        return repository.bodyweightEntries
    }
    var strainEntries: [StrainEntry] {
        resetAccountScopedEntriesIfNeeded()
        return repository.strainEntries
    }
    var injuryEntries: [InjuryEntry] {
        resetAccountScopedEntriesIfNeeded()
        return repository.injuryEntries
    }

    func updateBodyweight(_ entry: BodyweightEntry) {
        resetAccountScopedEntriesIfNeeded()
        repository.updateBodyweight(entry)
    }

    func deleteBodyweight(id: UUID) {
        resetAccountScopedEntriesIfNeeded()
        repository.deleteBodyweight(id: id)
    }

    private func resetAccountScopedEntriesIfNeeded() {
        guard cachedUserID != repository.currentProfile.id else { return }
        cachedUserID = repository.currentProfile.id
        cachedRecentStrengthTrends = nil
        cachedStrengthTierSummary = nil
        cachedStrengthTierSignature = nil
        cachedWorkoutStreak = nil
        cachedWorkoutStreakSignature = nil
        cachedHomeWeeklySummary = nil
        cachedHomeWeeklySummarySignature = nil
        cachedWeeklyVolumeByBodyPart = nil
        cachedWeeklyVolumeByBodyPartSignature = nil
        cachedWeeklyWorkingSetsByMuscle = nil
        cachedWeeklyWorkingSetsByMuscleSignature = nil
        cachedMuscleContributions = nil
        cachedMuscleContributionsSignature = nil
        cachedExerciseHistory = nil
        cachedExerciseHistorySignature = nil
        cachedExerciseProgressPoints = nil
        cachedExerciseProgressPointsSignature = nil
        cachedExerciseRecords.removeAll()
        cachedProgressExerciseOptions = nil
        cachedProgressExerciseOptionsSignature = nil
        cachedPreviousComparableWorkout = nil
        cachedPreviousComparableWorkoutSignature = nil
        cachedPlateauInsights = nil
        cachedPlateauInsightsSignature = nil
        cachedRecoverySummaries = nil
        cachedRecoverySummariesSignature = nil
        cachedMuscleFatigueScores = nil
        cachedMuscleFatigueScoresSignature = nil
        cachedWeekCompletion = nil
        cachedWeekCompletionSignature = nil
        cachedWorkoutHistoryIndex = nil
        cachedWorkoutHistoryRevision = nil
        cachedWorkoutHistoryPresentation = nil
        cachedWorkoutHistoryPresentationSignature = nil
        cachedCompletedWorkoutPresentation = nil
        cachedCompletedWorkoutPresentationSignature = nil
        repository.clearTrainingHealthEntries()
    }

    func completedWorkoutPresentation(
        for workoutID: UUID,
        fallback: CompletedWorkout,
        catalog: [TrainingExerciseCatalogItem],
        customTrainingExercisesRevision: Int
    ) -> CompletedWorkoutPresentation {
        let signature = CompletedWorkoutPresentationSignature(
            workoutID: workoutID,
            accountID: repository.currentProfile.id,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            customTrainingExercisesRevision: customTrainingExercisesRevision
        )
        if let cachedCompletedWorkoutPresentation,
           cachedCompletedWorkoutPresentationSignature == signature {
            return cachedCompletedWorkoutPresentation
        }

        let workout = repository.completedWorkouts.first { $0.id == workoutID } ?? fallback
        let exercises = workout.exercises.sorted { $0.order < $1.order }
        let completedSetsByExercise = Dictionary(
            grouping: workout.sets.filter(\.isComplete),
            by: \.prescriptionID
        ).mapValues { $0.sorted { $0.setNumber < $1.setNumber } }
        let exerciseIDs = Set(exercises.map(\.exerciseID))
        let trackingKinds = Dictionary(uniqueKeysWithValues: catalog.lazy
            .filter { exerciseIDs.contains($0.id) }
            .map { ($0.id, ExerciseTrackingKind($0.trackingType)) })
        let presentation = CompletedWorkoutPresentation(
            workout: workout,
            exercises: exercises,
            completedSetsByExercise: completedSetsByExercise,
            trackingKinds: trackingKinds
        )
        cachedCompletedWorkoutPresentationSignature = signature
        cachedCompletedWorkoutPresentation = presentation
        return presentation
    }

    var trainingHistoryWorkouts: [CompletedWorkout] {
        workoutHistoryIndex().workouts
    }

    func workoutHistoryPresentation(
        displayedMonth: Date,
        selectedDate: Date?,
        referenceDate: Date = .now
    ) -> WorkoutHistoryCalendarPresentation {
        let displayedMonth = WorkoutHistoryCalendarData.monthStart(for: displayedMonth, calendar: calendar)
        let currentMonth = WorkoutHistoryCalendarData.monthStart(for: referenceDate, calendar: calendar)
        let selectedDay = selectedDate.map(calendar.startOfDay)
        let signature = WorkoutHistoryPresentationSignature(
            displayedMonth: displayedMonth,
            selectedDay: selectedDay,
            currentMonth: currentMonth,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedWorkoutHistoryPresentation,
           cachedWorkoutHistoryPresentationSignature == signature {
            return cachedWorkoutHistoryPresentation
        }

        let index = workoutHistoryIndex()
        let earliestBrowsableMonth = calendar.date(byAdding: .year, value: -120, to: currentMonth) ?? currentMonth
        let latestBrowsableMonth = calendar.date(byAdding: .year, value: 120, to: currentMonth) ?? currentMonth
        let days = WorkoutHistoryCalendarData.days(
            in: displayedMonth,
            workoutCountsByDay: index.workoutCountsByDay,
            calendar: calendar
        )
        let presentation = WorkoutHistoryCalendarPresentation(
            workoutCount: index.workouts.count,
            currentMonth: currentMonth,
            firstBrowsableMonth: earliestBrowsableMonth,
            lastBrowsableMonth: latestBrowsableMonth,
            dailyVolume: WorkoutHistoryCalendarData.dailyVolume(
                workouts: days.compactMap(\.date).flatMap { index.workoutsByDay[calendar.startOfDay(for: $0), default: []] },
                startDate: displayedMonth, endDate: referenceDate,
                catalog: repository.trainingExerciseCatalog, calendar: calendar
            ),
            calendarDays: days,
            selectedWorkouts: selectedDay.flatMap { index.workoutsByDay[$0] } ?? [],
            mostRecentWorkoutDateByMonth: index.mostRecentWorkoutDateByMonth
        )
        cachedWorkoutHistoryPresentation = presentation
        cachedWorkoutHistoryPresentationSignature = signature
        return presentation
    }

    private func workoutHistoryIndex() -> WorkoutHistoryIndex {
        let revision = repository.completedWorkoutsRevision
        if let cachedWorkoutHistoryIndex, cachedWorkoutHistoryRevision == revision {
            return cachedWorkoutHistoryIndex
        }
        let index = WorkoutHistoryIndex(
            workouts: repository.completedWorkouts.filter { !$0.completedWorkingSets.isEmpty },
            calendar: calendar
        )
        cachedWorkoutHistoryIndex = index
        cachedWorkoutHistoryRevision = revision
        cachedWorkoutHistoryPresentation = nil
        cachedWorkoutHistoryPresentationSignature = nil
        return index
    }

    func recoverySummaries(referenceDate: Date = .now) -> [TrainingRecoverySummary] {
        let referenceMinute = calendar.dateInterval(of: .minute, for: referenceDate)?.start ?? referenceDate
        let signature = RecoverySummariesSignature(
            referenceMinute: referenceMinute,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedRecoverySummaries,
           cachedRecoverySummariesSignature == signature {
            return cachedRecoverySummaries
        }

        let weekAgo = calendar.date(byAdding: .day, value: -7, to: referenceDate) ?? referenceDate
        var workingSets: [ExerciseMuscleRegion: (lastTrained: Date, setCount: Int)] = [:]

        for workout in repository.completedWorkouts where workout.completedAt >= weekAgo && workout.completedAt <= referenceDate {
            let workingSetCounts = Dictionary(
                grouping: workout.sets.lazy.filter { $0.isComplete && !$0.isWarmup },
                by: \.prescriptionID
            ).mapValues(\.count)
            for exercise in workout.exercises {
                let count = workingSetCounts[exercise.id] ?? 0
                guard count > 0 else { continue }

                let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                    name: exercise.exerciseName,
                    bodyPart: exercise.bodyPart
                )
                for muscle in Set((profile.primary + profile.secondary).map(\.trainingSummaryRegion)) {
                    let existing = workingSets[muscle]
                    workingSets[muscle] = (
                        max(existing?.lastTrained ?? workout.completedAt, workout.completedAt),
                        (existing?.setCount ?? 0) + count
                    )
                }
            }
        }

        let summaries = workingSets.map { muscle, entry in
            TrainingRecoverySummary(
                muscle: muscle,
                setCount: entry.setCount,
                hoursSinceTraining: max(0, Int(referenceDate.timeIntervalSince(entry.lastTrained) / 3_600))
            )
        }
        .sorted {
            if $0.hoursSinceTraining == $1.hoursSinceTraining {
                return $0.setCount > $1.setCount
            }
            return $0.hoursSinceTraining < $1.hoursSinceTraining
        }

        cachedRecoverySummaries = summaries
        cachedRecoverySummariesSignature = signature
        return summaries
    }

    func latestWorkingSetDate(for muscle: ExerciseMuscleRegion) -> Date? {
        repository.completedWorkouts.filter { $0.completedAt <= .now }.sorted { $0.completedAt > $1.completedAt }.first { workout in
            let exerciseIDs = Set(workout.completedWorkingSets.map(\.prescriptionID))
            return workout.exercises.contains { exercise in
                guard exerciseIDs.contains(exercise.id) else { return false }
                let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(name: exercise.exerciseName, bodyPart: exercise.bodyPart)
                return (profile.primary + profile.secondary).contains { $0.trainingSummaryRegion == muscle }
            }
        }?.completedAt
    }

    func muscleFatigueScores(referenceDate: Date = .now) -> [(muscle: ExerciseMuscleRegion, score: Double)] {
        resetAccountScopedEntriesIfNeeded()
        let referenceMinute = calendar.dateInterval(of: .minute, for: referenceDate)?.start ?? referenceDate
        let signature = RecoverySummariesSignature(
            referenceMinute: referenceMinute,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedMuscleFatigueScores, cachedMuscleFatigueScoresSignature == signature {
            return cachedMuscleFatigueScores
        }
        var events: [ExerciseMuscleRegion: [(Date, Double)]] = [:]
        for workout in repository.completedWorkouts where workout.completedAt <= referenceDate {
            for exercise in workout.exercises {
                let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                    name: exercise.exerciseName,
                    bodyPart: exercise.bodyPart
                )
                let primary = Set(profile.primary.map(\.trainingSummaryRegion))
                let secondary = Set(profile.secondary.map(\.trainingSummaryRegion)).subtracting(primary)
                guard !primary.isEmpty || !secondary.isEmpty else { continue }
                let sets = workout.sets.filter { $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup }
                for set in sets {
                    let reserve = set.rpe.map { 10 - $0 }
                    let effort: Double
                    if let reserve {
                        effort = reserve <= 2 ? 1 : reserve >= 6 ? 0.3 : 1 - 0.7 * Double(reserve - 2) / 4
                    } else {
                        effort = set.isWarmup ? 0.3 : 1
                    }
                    let setWeight = set.isWarmup ? 0.3 : effort
                    for muscle in primary { events[muscle, default: []].append((workout.completedAt, setWeight)) }
                    for muscle in secondary { events[muscle, default: []].append((workout.completedAt, setWeight * 0.4)) }
                }
            }
        }
        let slowerRecoveringMuscles: Set<ExerciseMuscleRegion> = [.quads, .hamstrings, .glutes, .adductors, .calves, .spinalErectors]
        let fasterRecoveringMuscles: Set<ExerciseMuscleRegion> = [.frontDelts, .sideDelts, .rearDelts, .biceps, .triceps, .forearms, .abs, .obliques, .tibialis]
        var scores: [(muscle: ExerciseMuscleRegion, score: Double)] = []
        for (muscle, muscleEvents) in events {
            let halfLife: Double
            if slowerRecoveringMuscles.contains(muscle) {
                halfLife = 48
            } else if fasterRecoveringMuscles.contains(muscle) {
                halfLife = 24
            } else {
                halfLife = 30
            }
            var stimulus = 0.0
            for event in muscleEvents {
                let ageHours = max(0, referenceDate.timeIntervalSince(event.0) / 3_600)
                stimulus += event.1 * pow(0.5, ageHours / halfLife)
            }
            let score = 100.0 * (1.0 - exp(-stimulus))
            scores.append((muscle: muscle, score: score))
        }
        scores.sort { left, right in
            if left.score == right.score {
                return left.muscle.displayName < right.muscle.displayName
            }
            return left.score > right.score
        }
        cachedMuscleFatigueScores = scores
        cachedMuscleFatigueScoresSignature = signature
        return scores
    }

    private func trackingKind(for exerciseID: String) -> ExerciseTrackingKind {
        ExerciseTrackingKind(
            repository.trainingExerciseCatalog.first { $0.id == exerciseID }?.trackingType ?? "Weight + Reps"
        )
    }

    func completedPrescriptionCount(for session: WorkoutSession) -> Int {
        let prescriptionIDs = Set(prescriptions(for: session).map(\.id))
        let completedIDs = completedPrescriptionIDs(
            for: [session.id],
            within: prescriptionIDs
        )
        return completedIDs.count
    }

    func weekCompletion(for week: WorkoutWeek) -> Double {
        resetAccountScopedEntriesIfNeeded()
        let signature = WeekCompletionSignature(
            weekID: week.id,
            accountID: repository.currentProfile.id,
            programDataRevision: repository.programDataRevision,
            workoutSetLogsRevision: repository.workoutSetLogsRevision,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedWeekCompletion,
           cachedWeekCompletionSignature == signature {
            return cachedWeekCompletion
        }
        let weekSessions = sessions(for: week)
        let plannedPrescriptionIDs = Set(weekSessions.flatMap { prescriptions(for: $0).map(\.id) })
        guard !plannedPrescriptionIDs.isEmpty else {
            cachedWeekCompletion = 0
            cachedWeekCompletionSignature = signature
            return 0
        }
        let sessionIDs = Set(weekSessions.map(\.id))
        let completedIDs = completedPrescriptionIDs(for: sessionIDs, within: plannedPrescriptionIDs)
        let completion = Double(completedIDs.count) / Double(plannedPrescriptionIDs.count)
        cachedWeekCompletion = completion
        cachedWeekCompletionSignature = signature
        return completion
    }

    private func completedPrescriptionIDs(for sessionIDs: Set<UUID>, within plannedPrescriptionIDs: Set<UUID>) -> Set<UUID> {
        let prescriptions = repository.workoutPrescriptions.filter { plannedPrescriptionIDs.contains($0.id) }
        return ProgramWeekPresentation(
            sessions: repository.workoutSessions.filter { sessionIDs.contains($0.id) },
            prescriptions: prescriptions,
            workoutSetLogs: repository.workoutSetLogs,
            completedWorkouts: repository.completedWorkouts,
            catalog: []
        ).completedPrescriptionIDs
    }

    func lastCompletedWorkoutDate() -> Date? {
        repository.completedWorkouts
            .filter { !$0.completedWorkingSets.isEmpty }
            .map(\.completedAt)
            .max()
    }

    func workoutStreak(referenceDate: Date) -> Int {
        let signature = WorkoutStreakSignature(
            referenceDay: calendar.startOfDay(for: referenceDate),
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedWorkoutStreak,
           cachedWorkoutStreakSignature == signature {
            return cachedWorkoutStreak
        }

        let streak = WorkoutHistoryCalendarData.workoutStreaks(
            completedWorkoutDates: repository.completedWorkouts
                .filter { !$0.completedWorkingSets.isEmpty }
                .map(\.completedAt),
            referenceDate: referenceDate,
            calendar: calendar
        ).current
        cachedWorkoutStreakSignature = signature
        cachedWorkoutStreak = streak
        return streak
    }

    func volumeByBodyPart(planID: UUID, preferredUnit: UnitSystem) -> [String: Double] {
        volumeByBodyPart(
            workouts: repository.completedWorkouts.filter { $0.sourcePlanID == nil || $0.sourcePlanID == planID },
            preferredUnit: preferredUnit
        )
    }

    func hasFourFullWeeksOfHistory(referenceDate: Date = .now) -> Bool {
        guard let firstWorkout = repository.completedWorkouts
            .filter({ !$0.completedWorkingSets.isEmpty })
            .map(\.completedAt).min(),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: firstWorkout),
              let currentWeek = calendar.dateInterval(of: .weekOfYear, for: referenceDate),
              let baselineStart = calendar.date(byAdding: .weekOfYear, value: -4, to: currentWeek.start) else {
            return false
        }
        // Exclude the first, potentially partial week of logging.
        return firstWeek.end <= baselineStart
    }

    func weeklyVolumeByBodyPart(referenceDate: Date = .now, preferredUnit: UnitSystem) -> [String: Double] {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: referenceDate) else {
            return volumeByBodyPart(workouts: repository.completedWorkouts, preferredUnit: preferredUnit)
        }
        let signature = WeeklyVolumeByBodyPartSignature(
            week: week,
            preferredUnit: preferredUnit,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedWeeklyVolumeByBodyPart,
           cachedWeeklyVolumeByBodyPartSignature == signature {
            return cachedWeeklyVolumeByBodyPart
        }
        let volume = volumeByBodyPart(
            workouts: repository.completedWorkouts.filter {
                $0.completedAt >= week.start && $0.completedAt < week.end
            },
            preferredUnit: preferredUnit
        )
        cachedWeeklyVolumeByBodyPart = volume
        cachedWeeklyVolumeByBodyPartSignature = signature
        return volume
    }

    func weeklyWorkingSetsByMuscle(
        referenceDate: Date = .now,
        weekCount: Int = 4
    ) -> [MuscleTrainingWeek] {
        resetAccountScopedEntriesIfNeeded()
        guard weekCount > 0,
              let currentWeek = calendar.dateInterval(of: .weekOfYear, for: referenceDate) else { return [] }
        let signature = WeeklyWorkingSetsByMuscleSignature(
            weekStart: currentWeek.start,
            weekCount: weekCount,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedWeeklyWorkingSetsByMuscle,
           cachedWeeklyWorkingSetsByMuscleSignature == signature {
            return cachedWeeklyWorkingSetsByMuscle
        }

        let oldestWeekStart = calendar.date(byAdding: .weekOfYear, value: 1 - weekCount, to: currentWeek.start) ?? currentWeek.start
        let recentWorkouts = repository.completedWorkouts.filter {
            $0.completedAt >= oldestWeekStart && $0.completedAt < currentWeek.end
        }
        let historyStart = repository.completedWorkouts
            .filter { !$0.completedWorkingSets.isEmpty }
            .map(\.completedAt).min()
        let weeks: [MuscleTrainingWeek] = (0..<weekCount).reversed().compactMap { offset in
            guard let weekStart = calendar.date(
                byAdding: .weekOfYear,
                value: -offset,
                to: currentWeek.start
            ), let week = calendar.dateInterval(of: .weekOfYear, for: weekStart) else { return nil }

            var totals: [ExerciseMuscleRegion: Int] = [:]
            var secondaryTotals: [ExerciseMuscleRegion: Int] = [:]
            var daysByMuscle: [ExerciseMuscleRegion: Set<Date>] = [:]
            var trainingDays: Set<Date> = []
            var completedSetCount = 0
            for workout in recentWorkouts where workout.completedAt >= week.start && workout.completedAt < week.end {
                let countsByExercise = Dictionary(
                    grouping: workout.sets.lazy.filter { $0.isComplete && !$0.isWarmup },
                    by: { $0.prescriptionID }
                ).mapValues { $0.count }
                let day = calendar.startOfDay(for: workout.completedAt)
                let setCount = countsByExercise.values.reduce(0, +)
                completedSetCount += setCount
                if setCount > 0 { trainingDays.insert(day) }

                for exercise in workout.exercises {
                    let count = countsByExercise[exercise.id] ?? 0
                    guard count > 0 else { continue }
                    let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                        name: exercise.exerciseName,
                        bodyPart: exercise.bodyPart
                    )
                    let primary = Set(profile.primary.map(\.trainingSummaryRegion))
                    for muscle in primary {
                        totals[muscle, default: 0] += count
                        daysByMuscle[muscle, default: []].insert(day)
                    }
                    for muscle in Set(profile.secondary.map(\.trainingSummaryRegion)).subtracting(primary) {
                        secondaryTotals[muscle, default: 0] += count
                    }
                }
            }

            return MuscleTrainingWeek(
                weekStart: weekStart,
                weekEnd: week.end,
                historyStart: historyStart,
                counts: totals,
                secondaryCounts: secondaryTotals,
                trainingDays: daysByMuscle.mapValues(\.count),
                completedSetCount: completedSetCount,
                trainingDayCount: trainingDays.count
            )
        }
        cachedWeeklyWorkingSetsByMuscle = weeks
        cachedWeeklyWorkingSetsByMuscleSignature = signature
        return weeks
    }

    func completedMuscleSetComparison(
        weeks: [MuscleTrainingWeek],
        referenceDate: Date = .now
    ) -> (earlierWeek: Date, laterWeek: Date, changes: [ExerciseMuscleRegion: Int])? {
        let completedWeeks = weeks.filter { $0.weekEnd <= referenceDate }.suffix(2)
        guard completedWeeks.count == 2,
              let earlier = completedWeeks.first, let later = completedWeeks.last,
              earlier.hasFullHistory, later.hasFullHistory,
              earlier.weekEnd == later.weekStart else { return nil }
        let muscles = Set(earlier.counts.keys).union(later.counts.keys)
        let changes = Dictionary(uniqueKeysWithValues: muscles.map { muscle in
            (muscle, later.counts[muscle, default: 0] - earlier.counts[muscle, default: 0])
        })
        return (earlier.weekStart, later.weekStart, changes)
    }

    func plannedMuscleWorkload(
        for sessions: [WorkoutSession],
        in interval: DateInterval
    ) -> [ExerciseMuscleRegion: PlannedMuscleWorkload] {
        guard !sessions.isEmpty else { return [:] }
        let sessionIDs = Set(sessions.filter { $0.outcome != .rest }.map(\.id))
        let prescriptions = repository.workoutPrescriptions.filter { sessionIDs.contains($0.sessionID) && $0.sets > 0 }
        let workoutsBySession = Dictionary(grouping: completedWorkouts.filter {
            $0.completedAt >= interval.start && $0.completedAt < interval.end && $0.completedAt <= .now
                && $0.sourceSessionID.map(sessionIDs.contains) == true
        }, by: \.sourceSessionID)
        var workload: [ExerciseMuscleRegion: PlannedMuscleWorkload] = [:]
        for prescription in prescriptions {
            let profile = prescription.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                name: prescription.exerciseName, bodyPart: prescription.bodyPart
            )
            let plannedMuscles = Set(profile.primary.map(\.trainingSummaryRegion))
            var completedNumbers: [ExerciseMuscleRegion: Set<Int>] = [:]
            var days: [ExerciseMuscleRegion: Set<Date>] = [:]
            for workout in workoutsBySession[prescription.sessionID, default: []] {
                for exercise in workout.exercises where exercise.sourcePrescriptionID == prescription.id || exercise.id == prescription.id {
                    let actualProfile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                        name: exercise.exerciseName, bodyPart: exercise.bodyPart
                    )
                    let numbers = workout.completedWorkingSets.filter {
                        $0.prescriptionID == exercise.id && (1...prescription.sets).contains($0.setNumber)
                    }.map(\.setNumber)
                    guard !numbers.isEmpty else { continue }
                    for muscle in plannedMuscles.intersection(actualProfile.primary.map(\.trainingSummaryRegion)) {
                        completedNumbers[muscle, default: []].formUnion(numbers)
                        days[muscle, default: []].insert(calendar.startOfDay(for: workout.completedAt))
                    }
                }
            }
            for muscle in plannedMuscles {
                workload[muscle, default: PlannedMuscleWorkload()].plannedSets += prescription.sets
                workload[muscle, default: PlannedMuscleWorkload()].completedSets += completedNumbers[muscle, default: []].count
                workload[muscle, default: PlannedMuscleWorkload()].trainingDays.formUnion(days[muscle, default: []])
            }
        }
        return workload
    }

    func muscleContributions(
        for muscle: ExerciseMuscleRegion,
        referenceDate: Date = .now,
        customTrainingExercisesRevision: Int = 0
    ) -> [MuscleTrainingContribution] {
        resetAccountScopedEntriesIfNeeded()
        guard let week = calendar.dateInterval(of: .weekOfYear, for: referenceDate) else { return [] }
        let signature = MuscleContributionsSignature(
            accountID: repository.currentProfile.id,
            muscle: muscle,
            weekStart: week.start,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            customTrainingExercisesRevision: customTrainingExercisesRevision
        )
        if let cachedMuscleContributions, cachedMuscleContributionsSignature == signature {
            return cachedMuscleContributions
        }
        let trackingKinds = Dictionary(uniqueKeysWithValues: repository.trainingExerciseCatalog.map {
            ($0.id, ExerciseTrackingKind($0.trackingType))
        })
        let contributions = repository.completedWorkouts
            .filter { $0.completedAt >= week.start && $0.completedAt < week.end }
            .sorted { $0.completedAt > $1.completedAt }
            .flatMap { workout in
                let setsByExercise = Dictionary(grouping: workout.completedWorkingSets, by: \.prescriptionID)
                return workout.exercises.sorted { $0.order < $1.order }.compactMap { exercise -> MuscleTrainingContribution? in
                    let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                        name: exercise.exerciseName, bodyPart: exercise.bodyPart
                    )
                    let isPrimary = profile.primary.contains { $0.trainingSummaryRegion == muscle }
                    guard isPrimary || profile.secondary.contains(where: { $0.trainingSummaryRegion == muscle }),
                          let sets = setsByExercise[exercise.id], !sets.isEmpty else { return nil }
                    return MuscleTrainingContribution(
                        workout: workout,
                        exercise: exercise,
                        sets: sets.sorted { $0.setNumber < $1.setNumber },
                        isPrimary: isPrimary,
                        trackingKind: exercise.trackingType.map { ExerciseTrackingKind($0) }
                            ?? trackingKinds[exercise.exerciseID] ?? .weightReps
                    )
                }
            }
        cachedMuscleContributions = contributions
        cachedMuscleContributionsSignature = signature
        return contributions
    }

    func isRecoveryWorkout(_ workout: CompletedWorkout) -> Bool {
        guard let session = repository.workoutSessions.first(where: { $0.id == workout.sourceSessionID }),
              let week = repository.workoutWeeks.first(where: { $0.id == session.weekID }) else { return false }
        let description = "\(week.title) \(week.notes)".lowercased()
        return description.contains("deload") || description.contains("recovery")
    }

    func recentStrengthTrends(referenceDate: Date? = nil) -> [ExerciseStrengthTrend] {
        resetAccountScopedEntriesIfNeeded()
        let explicitReferenceDate = referenceDate
        let referenceDate = referenceDate ?? .now
        // Minute buckets avoid rescanning unchanged history during chart gestures.
        let cacheDate = explicitReferenceDate ?? Date(timeIntervalSince1970: floor(referenceDate.timeIntervalSince1970 / 60) * 60)
        if let cachedRecentStrengthTrends, cachedRecentStrengthDate == cacheDate,
           cachedRecentStrengthRevision == repository.completedWorkoutsRevision,
           cachedRecentStrengthProgramRevision == repository.programDataRevision {
            return cachedRecentStrengthTrends
        }
        let today = calendar.startOfDay(for: referenceDate)
        guard let start = calendar.date(byAdding: .day, value: -27, to: today),
              let midpoint = calendar.date(byAdding: .day, value: -13, to: today) else { return [] }
        var dailyMaxes: [String: [Date: Double]] = [:]
        var exercises: [String: WorkoutExerciseSnapshot] = [:]
        for workout in repository.completedWorkouts where
            workout.completedAt >= start && workout.completedAt <= referenceDate && !isRecoveryWorkout(workout) {
            let setsByExercise = Dictionary(grouping: workout.sets.filter { $0.isComplete && !$0.isWarmup }, by: \.prescriptionID)
            for exercise in workout.exercises {
                let kind = exercise.trackingType.map(ExerciseTrackingKind.init) ?? trackingKind(for: exercise.exerciseID)
                guard kind == .weightReps else { continue }
                let estimates = setsByExercise[exercise.id, default: []].compactMap { set -> Double? in
                    guard let weight = set.weight, weight.isFinite, weight > 0,
                          let reps = set.reps, (1...10).contains(reps) else { return nil }
                    let kilograms = MeasurementFormatting.normalizeToKilograms(weight, unit: set.recordedUnit)
                    let estimate = RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps)
                    return estimate.isFinite ? estimate : nil
                }
                guard let best = estimates.max() else { continue }
                let day = calendar.startOfDay(for: workout.completedAt)
                let previous = dailyMaxes[exercise.exerciseID]?[day] ?? 0
                dailyMaxes[exercise.exerciseID, default: [:]][day] = max(previous, best)
                if exercises[exercise.exerciseID] == nil { exercises[exercise.exerciseID] = exercise }
            }
        }
        let middleDay = calendar.startOfDay(for: midpoint)
        let trends = exercises.values.map { exercise in
            let days = dailyMaxes[exercise.exerciseID, default: [:]]
            let earlier = days.filter { $0.key < middleDay }.map(\.value)
            let recent = days.filter { $0.key >= middleDay }.map(\.value)
            let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(name: exercise.exerciseName, bodyPart: exercise.bodyPart)
            return ExerciseStrengthTrend(
                exerciseID: exercise.exerciseID, exerciseName: exercise.exerciseName,
                primaryMuscles: Array(Set(profile.primary.map(\.trainingSummaryRegion))).sorted { $0.rawValue < $1.rawValue },
                earlierAverageKilograms: earlier.isEmpty ? nil : earlier.reduce(0, +) / Double(earlier.count),
                recentAverageKilograms: recent.isEmpty ? nil : recent.reduce(0, +) / Double(recent.count),
                earlierDayCount: earlier.count, recentDayCount: recent.count
            )
        }.sorted { $0.exerciseName < $1.exerciseName }
        cachedRecentStrengthDate = cacheDate
        cachedRecentStrengthRevision = repository.completedWorkoutsRevision
        cachedRecentStrengthProgramRevision = repository.programDataRevision
        cachedRecentStrengthTrends = trends
        return trends
    }

    func strengthAttentionInsights(
        summary: StrengthTierSummary,
        activePlanExerciseIDs: Set<String>? = nil,
        trainingFocus: TrainingFocus? = nil,
        referenceDate: Date = .now
    ) -> [TrainingAttentionInsight] {
        let cutoff = referenceDate.addingTimeInterval(-28 * 24 * 3_600)
        var insights = plateauInsights(referenceDate: referenceDate)
            .map { plateau in
                let performances = plateau.performances.sorted { $0.performedAt > $1.performedAt }
                let latest = performances[0]
                let oldest = performances.last ?? latest
                let unit = repository.currentProfile.preferredUnit
                let recentSets = performances.map { performance in
                    "\(MeasurementFormatting.formatDisplayedWeight(performance.weightKilograms, unit: unit)) × \(performance.repetitions) on \(performance.performedAt.formatted(date: .abbreviated, time: .omitted))"
                }.joined(separator: "; ")
                let estimateChange = latest.estimatedOneRepMaxKilograms - oldest.estimatedOneRepMaxKilograms
                let estimateText = estimateChange == 0
                    ? "Estimated max is unchanged across these sessions."
                    : "Estimated max changed by \(estimateChange > 0 ? "+" : "−")\(MeasurementFormatting.formatDisplayedWeight(abs(estimateChange), unit: unit)) across these sessions."
                return TrainingAttentionInsight(
                    id: "plateau-\(plateau.exerciseID)",
                    title: "\(plateau.exerciseName) may be stalled",
                    evidence: "Last working sets: \(recentSets). \(estimateText)",
                    nextStep: "Check the prescribed reps and effort for the next \(plateau.exerciseName.lowercased()) session. Log all working sets and RPE so the app can tell whether to add load, repeat it, or adjust the plan."
                )
            }

        for lift in summary.liftProgress {
            let isCompetitionLift = RankingCalculator.strengthTierExerciseIDs.contains(lift.exerciseID)
            if let activePlanExerciseIDs,
               !activePlanExerciseIDs.contains(lift.exerciseID),
               !(isCompetitionLift && trainingFocus == .powerlifting) {
                continue
            }
            if activePlanExerciseIDs == nil, isCompetitionLift, trainingFocus != .powerlifting { continue }
            let sessionCount = repository.completedWorkouts.filter { workout in
                workout.completedAt >= cutoff && workout.completedAt <= referenceDate && workout.exercises.contains { exercise in
                    RankingCalculator.strengthTierExerciseID(for: exercise) == lift.exerciseID && workout.sets.contains {
                        $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup
                    }
                }
            }.count
            guard sessionCount < 2 else { continue }
            let recentSessions = repository.completedWorkouts
                .filter { workout in
                    workout.completedAt >= cutoff && workout.completedAt <= referenceDate && workout.exercises.contains { exercise in
                        RankingCalculator.strengthTierExerciseID(for: exercise) == lift.exerciseID && workout.sets.contains {
                            $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup
                        }
                    }
                }
                .sorted { $0.completedAt > $1.completedAt }
            let latestDate = recentSessions.first?.completedAt.formatted(date: .abbreviated, time: .omitted)
            let dateDetail = latestDate.map { " Most recent was \($0)." } ?? " No completed working sets were logged."
            insights.append(TrainingAttentionInsight(
                id: "frequency-\(lift.exerciseID)",
                title: "\(lift.exerciseName) has little recent practice",
                evidence: "\(sessionCount) completed working-set session\(sessionCount == 1 ? "" : "s") in the last 28 days.\(dateDetail)",
                nextStep: "Check whether \(lift.exerciseName.lowercased()) appears in your current plan and whether a scheduled session was skipped. If it is a priority, use the next planned session to record your prescribed sets and effort."
            ))
        }
        return Array(insights.prefix(2))
    }

    func muscleAttentionInsights(
        referenceDate: Date = .now,
        includeReferenceWeek: Bool = false,
        trainingFocus: TrainingFocus? = nil,
        plannedPrimaryMuscles: Set<ExerciseMuscleRegion> = []
    ) -> [TrainingAttentionInsight] {
        let weeks = weeklyWorkingSetsByMuscle(referenceDate: referenceDate)
        let completedWeeks = Array(includeReferenceWeek ? weeks.suffix(3) : weeks.dropLast())
            .filter(\.hasFullHistory)
        guard completedWeeks.count >= 2 else { return [] }

        var totals: [ExerciseMuscleRegion: Int] = [:]
        for week in completedWeeks {
            for (muscle, count) in week.counts {
                totals[muscle, default: 0] += count
            }
        }

        let pairs: [(ExerciseMuscleRegion, ExerciseMuscleRegion)] = [
            (.quads, .hamstrings), (.biceps, .triceps), (.frontDelts, .rearDelts)
        ]
        let insights: [(priority: Bool, gap: Int, insight: TrainingAttentionInsight)] = pairs.compactMap { first, second in
            let firstCount = totals[first, default: 0]
            let secondCount = totals[second, default: 0]
            let higher = firstCount >= secondCount ? first : second
            let lower = firstCount >= secondCount ? second : first
            let higherCount = max(firstCount, secondCount)
            let lowerCount = min(firstCount, secondCount)
            guard higherCount >= 8, higherCount - lowerCount >= 6, higherCount >= lowerCount * 2 else { return nil }
            let dates = "\(completedWeeks[0].weekStart.formatted(.dateTime.month(.abbreviated).day()))–\(completedWeeks[completedWeeks.count - 1].weekEnd.addingTimeInterval(-1).formatted(.dateTime.month(.abbreviated).day()))"
            let nextStep: String
            switch trainingFocus {
            case .powerlifting:
                nextStep = "Review this against your squat, bench, and deadlift priorities. Equal muscle set counts aren’t required."
            case .bodybuilding:
                nextStep = "If \(lower.displayName.lowercased()) is a growth priority, review its primary and secondary work in your plan."
            case .generalFitness:
                nextStep = "Review coverage across your routine, including secondary work, before changing your plan."
            case .mixed:
                nextStep = "Review this distribution against your current strength and muscle priorities."
            case nil:
                nextStep = "Review this distribution against your training priorities before changing your plan."
            }
            return (trainingFocus == .powerlifting && first == .quads, higherCount - lowerCount, TrainingAttentionInsight(
                id: "emphasis-\(first.rawValue)-\(second.rawValue)",
                title: "Less primary work for \(lower.displayName.lowercased())",
                evidence: "\(lower.displayName): \(lowerCount) sets; \(higher.displayName): \(higherCount). \(completedWeeks.count) full logged weeks · \(dates).",
                nextStep: nextStep
            ))
        }
        let missingPlannedMuscles = plannedPrimaryMuscles
            .filter { muscle in completedWeeks.reduce(0) { $0 + $1.counts[muscle, default: 0] } == 0 }
            .map { muscle in
                TrainingAttentionInsight(
                    id: "planned-muscle-\(muscle.rawValue)",
                    title: "No recent working sets for \(muscle.displayName.lowercased())",
                    evidence: "No primary working sets were logged across the last \(completedWeeks.count) complete weeks, though your active plan includes this muscle.",
                    nextStep: "Check whether the planned sessions were completed or whether this muscle is intentionally excluded."
                )
            }
        let prioritizedInsights = insights.sorted {
            if $0.priority != $1.priority { return $0.priority }
            if $0.gap == $1.gap { return $0.insight.id < $1.insight.id }
            return $0.gap > $1.gap
        }.map(\.insight)
        return prioritizedInsights + missingPlannedMuscles.sorted { $0.title < $1.title }
    }

    func homeWeeklySummary(
        referenceDate: Date = .now,
        currentWeek: WorkoutWeek?,
        preferredUnit: UnitSystem
    ) -> HomeWeeklySummary {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: referenceDate) else {
            return HomeWeeklySummary(points: [], completedWorkoutCount: 0, plannedWorkoutCount: 0, completedSetCount: 0, volume: 0, duration: 0)
        }

        let signature = HomeWeeklySummarySignature(
            week: interval,
            preferredUnit: preferredUnit,
            currentWeekID: currentWeek?.id,
            programDataRevision: repository.programDataRevision,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedHomeWeeklySummary, cachedHomeWeeklySummarySignature == signature {
            return cachedHomeWeeklySummary
        }

        let completedWorkouts = repository.completedWorkouts.filter {
            $0.completedAt >= interval.start && $0.completedAt < interval.end && !$0.completedWorkingSets.isEmpty
        }
        let byDay = Dictionary(grouping: completedWorkouts) { calendar.startOfDay(for: $0.completedAt) }
        let symbols = WorkoutHistoryCalendarData.weekdaySymbols(calendar: calendar)
        let points = (0..<7).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start
            let symbol = symbols.indices.contains(offset) ? symbols[offset] : ""
            let sessions = byDay[calendar.startOfDay(for: date), default: []]
            let volume = sessions.reduce(0.0) { $0 + workoutVolume($1, unit: preferredUnit) }
            return WeeklyPoint(date: date, day: symbol, count: sessions.count, volume: volume)
        }
        let sets = completedWorkouts.flatMap(\.completedWorkingSets)
        let summary = HomeWeeklySummary(
            points: points,
            completedWorkoutCount: completedWorkouts.count,
            plannedWorkoutCount: currentWeek.map { week in repository.workoutSessions.filter { $0.weekID == week.id }.count } ?? 0,
            completedSetCount: sets.count,
            volume: points.reduce(0.0) { $0 + $1.volume },
            duration: completedWorkouts.reduce(0) { $0 + $1.duration }
        )
        cachedHomeWeeklySummary = summary
        cachedHomeWeeklySummarySignature = signature
        return summary
    }

    private func workoutVolume(_ workout: CompletedWorkout, unit: UnitSystem) -> Double {
        workout.totalVolume(in: unit, catalog: repository.trainingExerciseCatalog)
    }

    func tierHistory(days: Int, submissions: [LiftSubmission], through end: Date = .now) -> [String: [TierHistoryPoint]] {
        guard days > 0, let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: end)) else { return [:] }
        var daily: [String: [Date: Double]] = [:]
        func include(_ performances: [StrengthLiftPerformance], at date: Date) {
            let day = calendar.startOfDay(for: date)
            for entry in performances where entry.estimatedOneRepMaxKilograms.isFinite {
                let previous = daily[entry.exerciseID]?[day] ?? 0
                daily[entry.exerciseID, default: [:]][day] = max(previous, entry.estimatedOneRepMaxKilograms)
            }
        }
        for workout in repository.completedWorkouts where workout.completedAt >= start && workout.completedAt <= end {
            include(RankingCalculator.strengthPerformances(from: [workout]), at: workout.completedAt)
        }
        for lift in submissions where lift.userID == repository.currentProfile.id && lift.performedAt >= start && lift.performedAt <= end {
            include(RankingCalculator.strengthPerformances(fromSubmissions: [lift]), at: lift.performedAt)
        }
        return daily.mapValues { values in
            values.map { TierHistoryPoint(date: $0.key, kg: $0.value) }.sorted { $0.date < $1.date }
        }
    }

    func trainingRecap(in interval: DateInterval) -> TrainingRecapSummary {
        let workouts = repository.completedWorkouts.filter {
            $0.completedAt >= interval.start && $0.completedAt < interval.end && !$0.completedWorkingSets.isEmpty
        }
        var exerciseIDs = Set<String>()
        var exerciseSetCounts: [String: Int] = [:]
        for workout in workouts {
            let setsByExercise = Dictionary(grouping: workout.completedWorkingSets, by: \.prescriptionID)
            for exercise in workout.exercises {
                guard let sets = setsByExercise[exercise.id], !sets.isEmpty else { continue }
                exerciseIDs.insert(exercise.exerciseID)
                exerciseSetCounts[exercise.exerciseName, default: 0] += sets.count
            }
        }
        return TrainingRecapSummary(
            workoutCount: workouts.count,
            trainingDayCount: Set(workouts.map { calendar.startOfDay(for: $0.completedAt) }).count,
            workingSetCount: workouts.reduce(0) { $0 + $1.completedWorkingSets.count },
            duration: workouts.reduce(0) { $0 + $1.duration },
            volumeKilograms: workouts.reduce(0) { total, workout in
                total + workoutVolume(workout, unit: .kilograms)
            },
            exerciseCount: exerciseIDs.count,
            exerciseSetCounts: exerciseSetCounts
        )
    }

    func recapExerciseTrends(in interval: DateInterval, setupFilter: ExerciseHistorySetupFilter = .all) -> [(exercise: TrainingExerciseCatalogItem, points: [ExerciseProgressPoint])] {
        let end = min(Date.now, interval.end.addingTimeInterval(-0.001))
        guard end >= interval.start else { return [] }
        let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: interval.start), to: calendar.startOfDay(for: end)).day ?? 0) + 1
        return repository.trainingExerciseCatalog.compactMap { exercise in
            let filter: ExerciseHistorySetupFilter = MachineLoadType.applies(to: exercise.equipment, trackingType: exercise.trackingType) ? setupFilter : .all
            let points = recentExerciseTrend(for: exercise.id, referenceDate: end, days: days, setupFilter: filter)
                .filter { $0.date >= interval.start && $0.date < interval.end }
            return points.count >= 2 ? (exercise: exercise, points: points) : nil
        }.sorted { $0.exercise.name < $1.exercise.name }
    }

    func workoutHistoryCSV() -> String {
        func cell(_ value: String) -> String {
            let text = ["=", "+", "-", "@", "\t", "\r", "\n"].contains(where: { value.hasPrefix($0) }) ? "'" + value : value
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let formatter = ISO8601DateFormatter()
        var rows = [["workout_id", "workout_name", "started_at_utc", "completed_at_utc", "duration_seconds", "set_id", "performed_at_utc", "exercise_id", "exercise_name", "tracking_type", "set_number", "is_warmup", "is_complete", "recorded_weight", "recorded_unit", "weight_kg", "reps", "duration_seconds_set", "rpe"]]
        for workout in repository.completedWorkouts.sorted(by: { $0.completedAt < $1.completedAt }) {
            let prefix = [workout.id.uuidString, workout.name, formatter.string(from: workout.startedAt), formatter.string(from: workout.completedAt), String(workout.duration)]
            if workout.sets.isEmpty { rows.append(prefix + Array(repeating: "", count: 14)) }
            for set in workout.sets.sorted(by: { ($0.prescriptionID.uuidString, $0.setNumber) < ($1.prescriptionID.uuidString, $1.setNumber) }) {
                let exercise = workout.exercises.first { $0.id == set.prescriptionID }
                let rawType = exercise?.trackingType ?? repository.trainingExerciseCatalog.first { $0.id == exercise?.exerciseID }?.trackingType
                let kind = ExerciseTrackingKind(rawType ?? "Weight + Reps")
                let weight = set.weight.map { String($0) } ?? ""
                let kilograms = set.weight.map { String(MeasurementFormatting.normalizeToKilograms($0, unit: set.recordedUnit)) } ?? ""
                let value = set.reps.map { String($0) } ?? ""
                rows.append(prefix + [set.id.uuidString, formatter.string(from: set.performedAt), exercise?.exerciseID ?? "", exercise?.exerciseName ?? "", rawType ?? "Weight + Reps", String(set.setNumber), String(set.isWarmup), String(set.isComplete), weight, set.recordedUnit.shortLabel, kilograms, kind.usesDuration ? "" : value, kind.usesDuration ? value : "", set.rpe.map { String($0) } ?? ""])
            }
        }
        return rows.map { $0.map(cell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    private func volumeByBodyPart(workouts: [CompletedWorkout], preferredUnit: UnitSystem) -> [String: Double] {
        var totals: [String: Double] = [:]
        let trackingKindsByExerciseID = Dictionary(
            repository.trainingExerciseCatalog.map { ($0.id, ExerciseTrackingKind($0.trackingType)) },
            uniquingKeysWith: { first, _ in first }
        )
        for workout in workouts {
            let workingSetsByExercise = Dictionary(
                grouping: workout.sets.lazy.filter { $0.isComplete && !$0.isWarmup },
                by: \.prescriptionID
            )
            for exercise in workout.exercises {
                guard (trackingKindsByExerciseID[exercise.exerciseID] ?? .weightReps) == .weightReps else { continue }
                let volume = (workingSetsByExercise[exercise.id] ?? []).reduce(0) { total, set in
                    guard let weight = set.weight, let reps = set.reps else { return total }
                    let displayedWeight: Double
                    if set.recordedUnit == preferredUnit {
                        displayedWeight = weight
                    } else if preferredUnit == .kilograms {
                        displayedWeight = RankingCalculator.poundsToKilograms(weight)
                    } else {
                        displayedWeight = RankingCalculator.kilogramsToPounds(weight)
                    }
                    return total + (displayedWeight * Double(reps))
                }
                let profile = exercise.muscleProfile ?? ExerciseMuscleProfileResolver.profile(
                    name: exercise.exerciseName,
                    bodyPart: exercise.bodyPart
                )
                let muscles = Set(profile.primary.map(\.trainingSummaryRegion))
                guard !muscles.isEmpty else {
                    totals[exercise.bodyPart, default: 0] += volume
                    continue
                }
                let volumePerMuscle = volume / Double(muscles.count)
                for muscle in muscles {
                    totals[muscle.displayName, default: 0] += volumePerMuscle
                }
            }
        }
        return totals
    }

    func weekOptions(planID: UUID) -> [Int] {
        let programWeeks = Set(repository.workoutWeeks.filter { $0.planID == planID }.map(\.weekNumber))
        let legacyWeeks = Set(repository.workoutEntries.filter { $0.planID == planID }.map(\.week))
        return Array(programWeeks.union(legacyWeeks).union([1])).sorted()
    }

    func workoutDays(week: Int, planID: UUID) -> [WorkoutDaySummary] {
        let entries = repository.workoutEntries.filter { $0.planID == planID && $0.week == week }
        let grouped = Dictionary(grouping: entries, by: \.workout)
        return grouped.values.map { entries in
            WorkoutDaySummary(
                day: entries.first?.day ?? "",
                workout: entries.first?.workout ?? "",
                exercises: entries.count,
                completed: entries.filter(\.isDone).count
            )
        }
        .sorted { lhs, rhs in
            let order = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
            return (order.firstIndex(of: lhs.day) ?? 99) < (order.firstIndex(of: rhs.day) ?? 99)
        }
    }

    func strengthBalance(week: Int, planID: UUID) -> StrengthBalance {
        let entries = repository.workoutEntries.filter { $0.planID == planID && $0.week == week && $0.isDone }
        let categories = ["Push", "Pull", "Legs", "Shoulders/Arms", "Core"]
        var volumes = Dictionary(uniqueKeysWithValues: categories.map { ($0, 0.0) })
        for entry in entries {
            volumes[trainingCategory(for: entry), default: 0] += entry.volume
        }
        let nonZero = volumes.values.filter { $0 > 0 }
        let maxVolume = nonZero.max() ?? 1
        let minVolume = nonZero.min() ?? 0
        let score = maxVolume == 0 ? 0 : Int((minVolume / maxVolume) * 100)
        let minimumVolume = volumes.values.min() ?? 0
        let weakest = categories.first { volumes[$0] == minimumVolume } ?? "Core"
        let label = score >= 75 ? "Balanced" : score >= 45 ? "Developing" : "Needs attention"
        return StrengthBalance(score: score, label: label, weakest: weakest, volumes: volumes)
    }

    func exerciseHistory(for exerciseID: String, setupFilter: ExerciseHistorySetupFilter = .all) -> [ExerciseHistoryEntry] {
        let trackingKind = trackingKind(for: exerciseID)
        let signature = ExerciseHistorySignature(
            userID: repository.currentProfile.id,
            exerciseID: exerciseID,
            trackingKind: trackingKind,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            setupFilter: setupFilter
        )
        if let cachedExerciseHistory, cachedExerciseHistorySignature == signature {
            return cachedExerciseHistory
        }
        let history = repository.completedWorkouts.compactMap { workout -> ExerciseHistoryEntry? in
            let snapshotIDs = Set(workout.exercises.filter {
                $0.exerciseID == exerciseID && setupFilter.includes($0.machineLoadType)
            }.map(\.id))
            let sets = workout.sets.filter {
                snapshotIDs.contains($0.prescriptionID) && $0.isComplete && !$0.isWarmup
            }
            let normalized = sets.compactMap { set -> (weight: Double, reps: Int, estimatedMax: Double, volume: Double)? in
                guard trackingKind == .weightReps else { return nil }
                guard let weight = set.weight, weight.isFinite, weight > 0, let reps = set.reps, reps > 0 else { return nil }
                let kilograms = set.recordedUnit == .kilograms
                    ? weight
                    : RankingCalculator.poundsToKilograms(weight)
                return (
                    weight: kilograms,
                    reps: reps,
                    estimatedMax: (1...10).contains(reps) ? RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps) : 0,
                    volume: kilograms * Double(reps)
                )
            }
            guard !sets.isEmpty else { return nil }
            let best = normalized.max {
                if $0.estimatedMax != $1.estimatedMax { return $0.estimatedMax < $1.estimatedMax }
                if $0.volume != $1.volume { return $0.volume < $1.volume }
                return $0.weight < $1.weight
            }
            let bestRepsOrDuration = sets.compactMap(\.reps).max()
            return ExerciseHistoryEntry(
                workout: workout,
                sets: sets,
                bestWeightKilograms: best?.weight,
                bestRepetitions: best?.reps ?? bestRepsOrDuration,
                estimatedOneRepMaxKilograms: best.flatMap { $0.estimatedMax > 0 ? $0.estimatedMax : nil },
                sessionVolumeKilograms: normalized.reduce(0) { $0 + $1.volume }
            )
        }
        .sorted { $0.workout.completedAt > $1.workout.completedAt }
        cachedExerciseHistorySignature = signature
        cachedExerciseHistory = history
        return history
    }

    func exerciseProgressPoints(for exerciseID: String, preferredUnit: UnitSystem, setupFilter: ExerciseHistorySetupFilter = .all) -> [ExerciseProgressPoint] {
        let signature = ExerciseProgressPointsSignature(
            userID: repository.currentProfile.id,
            exerciseID: exerciseID,
            preferredUnit: preferredUnit,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            setupFilter: setupFilter
        )
        if let cachedExerciseProgressPoints,
           cachedExerciseProgressPointsSignature == signature {
            return cachedExerciseProgressPoints
        }
        let points = WorkoutProgressPresentation.progressPoints(
            from: repository.completedWorkouts,
            exerciseID: exerciseID,
            preferredUnit: preferredUnit,
            setupFilter: setupFilter
        )
        cachedExerciseProgressPointsSignature = signature
        cachedExerciseProgressPoints = points
        return points
    }

    func recentExerciseIDs(limit: Int) -> [String] {
        var result: [String] = []
        for workout in completedWorkouts.sorted(by: { $0.completedAt > $1.completedAt }) where workout.completedAt <= .now {
            let loggedIDs = Set(workout.completedWorkingSets.map(\.prescriptionID))
            for exercise in workout.exercises where loggedIDs.contains(exercise.id) && !result.contains(exercise.exerciseID) {
                guard result.count < limit else { return result }
                result.append(exercise.exerciseID)
            }
        }
        return result
    }

    func exercisePerformances(
        since start: Date,
        through end: Date = .now,
        planID: UUID? = nil,
        sessionIDs: Set<UUID>? = nil,
        exerciseID: String? = nil,
        setupFilter: ExerciseHistorySetupFilter = .all
    ) -> [String: [ExerciseWorkoutPerformance]] {
        let catalogKinds = Dictionary(uniqueKeysWithValues: repository.trainingExerciseCatalog.map {
            ($0.id, ExerciseTrackingKind($0.trackingType))
        })
        let workouts = completedWorkouts.filter { workout in
            guard workout.completedAt >= start && workout.completedAt <= end,
                  planID == nil || workout.sourcePlanID == planID,
                  !isRecoveryWorkout(workout) else { return false }
            if let sessionIDs { return workout.sourceSessionID.map(sessionIDs.contains) == true }
            return true
        }.sorted { $0.completedAt < $1.completedAt }
        var history: [String: [ExerciseWorkoutPerformance]] = [:]
        for workout in workouts {
            let setsByExercise = Dictionary(grouping: workout.sets.filter { !$0.isWarmup }, by: \.prescriptionID)
            for exercise in workout.exercises where exerciseID == nil || exercise.exerciseID == exerciseID {
                let kind = exercise.trackingType.map { ExerciseTrackingKind($0) } ?? catalogKinds[exercise.exerciseID] ?? .weightReps
                guard !MachineLoadType.applies(to: exercise.equipment, trackingType: kind.rawValue) || setupFilter.includes(exercise.machineLoadType) else { continue }
                guard [.weightReps, .bodyweightReps, .repsOnly].contains(kind),
                      let sets = setsByExercise[exercise.id] else { continue }
                let performance = ExerciseWorkoutPerformance(
                    workout: workout, exercise: exercise,
                    sets: sets.sorted { $0.setNumber < $1.setNumber }, trackingKind: kind
                )
                history[exercise.exerciseID, default: []].append(performance)
            }
        }
        return history
    }

    func recentExerciseTrend(for exerciseID: String, referenceDate: Date = .now, days: Int? = nil, since startDate: Date? = nil, planID: UUID? = nil, setupFilter: ExerciseHistorySetupFilter = .all) -> [ExerciseProgressPoint] {
        let eligibleIDs = Set(completedWorkouts.filter {
            $0.completedAt <= referenceDate && !isRecoveryWorkout($0)
                && (planID == nil || $0.sourcePlanID == planID)
        }.map(\.id))
        let usesRepetitions = [.bodyweightReps, .repsOnly].contains(trackingKind(for: exerciseID))
        let points = (usesRepetitions
            ? repetitionProgressPoints(for: exerciseID, setupFilter: setupFilter)
            : exerciseProgressPoints(for: exerciseID, preferredUnit: .kilograms, setupFilter: setupFilter))
            .filter { $0.workoutID.map(eligibleIDs.contains) ?? false }
        let daily = usesRepetitions
            ? ExerciseProgressSeries.dailyHighestRepetitions(from: points)
            : ExerciseProgressSeries.dailyHighestEstimatedOneRepMax(from: points)
        if let days, let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: referenceDate)) {
            return daily.filter { $0.date >= start }
        }
        if let startDate {
            return daily.filter { $0.date >= calendar.startOfDay(for: startDate) }
        }
        return Array(daily.suffix(2))
    }

    func repetitionProgressPoints(for exerciseID: String, setupFilter: ExerciseHistorySetupFilter = .all) -> [ExerciseProgressPoint] {
        guard [.bodyweightReps, .repsOnly].contains(trackingKind(for: exerciseID)) else { return [] }
        return exerciseHistory(for: exerciseID, setupFilter: setupFilter).flatMap { entry in
            entry.sets.compactMap { set in
                guard let reps = set.reps, reps > 0 else { return nil }
                return ExerciseProgressPoint(id: set.id, date: entry.workout.completedAt, weight: 0, reps: reps, unit: set.recordedUnit, workoutID: entry.workout.id)
            }
        }
    }

    func exerciseRecords(for exerciseID: String, setupFilter: ExerciseHistorySetupFilter = .all) -> ExerciseRecords {
        let trackingKind = trackingKind(for: exerciseID)
        let signature = ExerciseHistorySignature(
            userID: repository.currentProfile.id,
            exerciseID: exerciseID,
            trackingKind: trackingKind,
            completedWorkoutsRevision: repository.completedWorkoutsRevision,
            setupFilter: setupFilter
        )
        if let cached = cachedExerciseRecords[exerciseID], cached.signature == signature {
            return cached.records
        }
        let history = exerciseHistory(for: exerciseID, setupFilter: setupFilter)
        let normalizedSets = history.flatMap { entry in entry.sets.compactMap { set -> (weight: Double, reps: Int, workoutID: UUID)? in
            guard trackingKind == .weightReps else { return nil }
            guard let weight = set.weight, weight.isFinite, weight > 0, let reps = set.reps, reps > 0 else { return nil }
            return (set.recordedUnit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight), reps, entry.workout.id)
        } }
        let estimatedMaxes = normalizedSets.filter { (1...10).contains($0.reps) }.map {
            (value: RankingCalculator.epleyOneRepMax(weight: $0.weight, repetitions: $0.reps), workoutID: $0.workoutID)
        }
        let setVolumes = normalizedSets.map { (value: $0.weight * Double($0.reps), workoutID: $0.workoutID) }
        let sessionVolumes = history.map(\.sessionVolumeKilograms).filter { $0 > 0 }
        let records = ExerciseRecords(
            bestEstimatedOneRepMaxKilograms: estimatedMaxes.max { $0.value < $1.value }?.value,
            bestSessionVolumeKilograms: sessionVolumes.max(),
            bestSetVolumeKilograms: setVolumes.max { $0.value < $1.value }?.value,
            heaviestWeightKilograms: normalizedSets.map(\.weight).max(),
            mostRepetitions: history.flatMap(\.sets).compactMap(\.reps).max(),
            estimatedMaxWorkoutID: estimatedMaxes.max { $0.value < $1.value }?.workoutID,
            sessionVolumeWorkoutID: history.filter { $0.sessionVolumeKilograms > 0 }.max { $0.sessionVolumeKilograms < $1.sessionVolumeKilograms }?.workout.id,
            setVolumeWorkoutID: setVolumes.max { $0.value < $1.value }?.workoutID,
            heaviestWeightWorkoutID: normalizedSets.max { $0.weight < $1.weight }?.workoutID,
            repetitionsWorkoutID: history.filter { $0.bestRepetitions != nil }.max { ($0.bestRepetitions ?? 0) < ($1.bestRepetitions ?? 0) }?.workout.id
        )
        cachedExerciseRecords[exerciseID] = (signature, records)
        return records
    }

    var plateauInsights: [PlateauInsight] {
        plateauInsights(referenceDate: calendar.dateInterval(of: .day, for: .now)!.end.addingTimeInterval(-1))
    }

    private func plateauInsights(referenceDate: Date?) -> [PlateauInsight] {
        let signature = WorkoutHistorySignature(
            userID: repository.currentProfile.id,
            completedWorkoutsRevision: repository.completedWorkoutsRevision
        )
        if let cachedPlateauInsights, cachedPlateauInsightsSignature == signature,
           cachedPlateauReferenceDate == referenceDate,
           cachedPlateauProgramRevision == repository.programDataRevision {
            return cachedPlateauInsights
        }
        var exerciseNames: [String: String] = [:]
        var performancesByExercise: [String: [PlateauPerformance]] = [:]

        for workout in repository.completedWorkouts.sorted(by: { $0.completedAt > $1.completedAt }) {
            if let referenceDate {
                guard workout.completedAt <= referenceDate,
                      workout.completedAt >= referenceDate.addingTimeInterval(-28 * 86_400),
                      !isRecoveryWorkout(workout) else { continue }
            }
            for exercise in workout.exercises {
                guard trackingKind(for: exercise.exerciseID) == .weightReps else { continue }
                let sets = workout.sets.filter {
                    $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup
                }
                guard !sets.isEmpty else { continue }
                let normalizedSets = sets.compactMap { set -> (WorkoutSetLog, Double, Int)? in
                    guard let weight = set.weight, weight.isFinite, weight > 0, let reps = set.reps, reps > 0 else { return nil }
                    let kilograms = set.recordedUnit == .kilograms
                        ? weight
                        : RankingCalculator.poundsToKilograms(weight)
                    return (set, kilograms, reps)
                }
                guard let best = normalizedSets.filter({ (1...10).contains($0.2) }).max(by: {
                    RankingCalculator.epleyOneRepMax(weight: $0.1, repetitions: $0.2) <
                        RankingCalculator.epleyOneRepMax(weight: $1.1, repetitions: $1.2)
                }) else { continue }

                let volume = normalizedSets.reduce(0) { $0 + ($1.1 * Double($1.2)) }
                exerciseNames[exercise.exerciseID] = exercise.exerciseName
                performancesByExercise[exercise.exerciseID, default: []].append(
                    PlateauPerformance(
                        id: best.0.id,
                        workoutID: workout.id,
                        performedAt: workout.completedAt,
                        weightKilograms: best.1,
                        repetitions: best.2,
                        estimatedOneRepMaxKilograms: RankingCalculator.epleyOneRepMax(
                            weight: best.1,
                            repetitions: best.2
                        ),
                        volumeKilograms: volume
                    )
                )
            }
        }

        let insights: [PlateauInsight] = performancesByExercise.compactMap { exerciseID, performances in
            let recent = Array(performances.sorted { $0.performedAt > $1.performedAt }.prefix(3))
            guard RankingCalculator.isPlateau(performances: recent), let latest = recent.first else { return nil }
            return PlateauInsight(
                id: "\(exerciseID)-\(Int(latest.performedAt.timeIntervalSince1970))",
                exerciseID: exerciseID,
                exerciseName: exerciseNames[exerciseID] ?? "Exercise",
                performances: recent
            )
        }
        .sorted {
            if $0.latestPerformance.performedAt == $1.latestPerformance.performedAt {
                return $0.exerciseID < $1.exerciseID
            }
            return $0.latestPerformance.performedAt > $1.latestPerformance.performedAt
        }
        cachedPlateauInsightsSignature = signature
        cachedPlateauReferenceDate = referenceDate
        cachedPlateauProgramRevision = repository.programDataRevision
        cachedPlateauInsights = insights
        return insights
    }

    private func sessions(for week: WorkoutWeek) -> [WorkoutSession] {
        repository.workoutSessions
            .filter { $0.weekID == week.id }
            .sorted { $0.order < $1.order }
    }

    private func prescriptions(for session: WorkoutSession) -> [WorkoutExercisePrescription] {
        repository.workoutPrescriptions
            .filter { $0.sessionID == session.id }
            .sorted { $0.order < $1.order }
    }

    private func trainingCategory(for entry: WorkoutExerciseEntry) -> String {
        let text = "\(entry.exercise) \(entry.workout) \(entry.muscleGroup)".lowercased()
        if text.contains("crunch") || text.contains("core") { return "Core" }
        if text.contains("curl") || text.contains("triceps") || text.contains("lateral") || text.contains("shoulder") {
            return "Shoulders/Arms"
        }
        if text.contains("row") || text.contains("pulldown") || text.contains("pull") || text.contains("lat") {
            return "Pull"
        }
        if text.contains("squat") || text.contains("leg") || text.contains("hamstring") ||
            text.contains("glute") || text.contains("deadlift") {
            return "Legs"
        }
        return "Push"
    }
}

private struct StrengthTierSignature: Equatable {
    let bodyweightPounds: Double
    let sexCategory: SexCategory
    let completedWorkoutsRevision: Int
    let additionalPerformances: [StrengthLiftPerformance]

    init(
        completedWorkoutsRevision: Int,
        profile: UserProfile,
        additionalPerformances: [StrengthLiftPerformance]
    ) {
        bodyweightPounds = profile.bodyweightPounds
        sexCategory = profile.sexCategory
        self.completedWorkoutsRevision = completedWorkoutsRevision
        self.additionalPerformances = additionalPerformances
    }
}

private struct WorkoutStreakSignature: Equatable {
    let referenceDay: Date
    let completedWorkoutsRevision: Int

    init(referenceDay: Date, completedWorkoutsRevision: Int) {
        self.referenceDay = referenceDay
        self.completedWorkoutsRevision = completedWorkoutsRevision
    }
}

private struct ExerciseHistorySignature: Equatable {
    let userID: UUID
    let exerciseID: String
    let trackingKind: ExerciseTrackingKind
    let completedWorkoutsRevision: Int
    let setupFilter: ExerciseHistorySetupFilter
}

private struct ExerciseProgressPointsSignature: Equatable {
    let userID: UUID
    let exerciseID: String
    let preferredUnit: UnitSystem
    let completedWorkoutsRevision: Int
    let setupFilter: ExerciseHistorySetupFilter
}

private struct WorkoutHistorySignature: Equatable {
    let userID: UUID
    let completedWorkoutsRevision: Int
}

private struct ProgressExerciseOptionsSignature: Equatable {
    let accountID: UUID
    let customTrainingExercisesRevision: Int
}

private struct PreviousComparableWorkoutSignature: Equatable {
    let accountID: UUID
    let sessionID: UUID
    let workoutName: String
    let completedWorkoutsRevision: Int
}

private struct WorkoutHistoryPresentationSignature: Equatable {
    let displayedMonth: Date
    let selectedDay: Date?
    let currentMonth: Date
    let completedWorkoutsRevision: Int
}

private struct CompletedWorkoutPresentationSignature: Equatable {
    let workoutID: UUID
    let accountID: UUID
    let completedWorkoutsRevision: Int
    let customTrainingExercisesRevision: Int
}

private struct WorkoutHistoryIndex {
    let workouts: [CompletedWorkout]
    let workoutCountsByDay: [Date: Int]
    let workoutsByDay: [Date: [CompletedWorkout]]
    let mostRecentWorkoutDateByMonth: [Date: Date]

    init(workouts: [CompletedWorkout], calendar: Calendar) {
        self.workouts = workouts
        let workoutsByDay = Dictionary(grouping: workouts) {
            calendar.startOfDay(for: $0.completedAt)
        }.mapValues { workouts in
            workouts.sorted { $0.completedAt > $1.completedAt }
        }
        self.workoutsByDay = workoutsByDay
        workoutCountsByDay = workoutsByDay.mapValues(\.count)

        var mostRecentWorkoutDateByMonth: [Date: Date] = [:]
        for workout in workouts {
            let month = WorkoutHistoryCalendarData.monthStart(for: workout.completedAt, calendar: calendar)
            mostRecentWorkoutDateByMonth[month] = max(
                mostRecentWorkoutDateByMonth[month] ?? workout.completedAt,
                workout.completedAt
            )
        }
        self.mostRecentWorkoutDateByMonth = mostRecentWorkoutDateByMonth
    }
}

private struct RecoverySummariesSignature: Equatable {
    let referenceMinute: Date
    let completedWorkoutsRevision: Int
}

private struct WeekCompletionSignature: Equatable {
    let weekID: UUID
    let accountID: UUID
    let programDataRevision: Int
    let workoutSetLogsRevision: Int
    let completedWorkoutsRevision: Int
}

private struct WeeklyVolumeByBodyPartSignature: Equatable {
    let weekStart: Date
    let weekEnd: Date
    let preferredUnit: UnitSystem
    let completedWorkoutsRevision: Int

    init(
        week: DateInterval,
        preferredUnit: UnitSystem,
        completedWorkoutsRevision: Int
    ) {
        self.weekStart = week.start
        self.weekEnd = week.end
        self.preferredUnit = preferredUnit
        self.completedWorkoutsRevision = completedWorkoutsRevision
    }
}

private struct MuscleContributionsSignature: Equatable {
    let accountID: UUID
    let muscle: ExerciseMuscleRegion
    let weekStart: Date
    let completedWorkoutsRevision: Int
    let customTrainingExercisesRevision: Int
}

private struct WeeklyWorkingSetsByMuscleSignature: Equatable {
    let weekStart: Date
    let weekCount: Int
    let completedWorkoutsRevision: Int
}

private struct HomeWeeklySummarySignature: Equatable {
    let weekStart: Date
    let weekEnd: Date
    let preferredUnit: UnitSystem
    let currentWeekID: UUID?
    private let programDataRevision: Int
    private let completedWorkoutsRevision: Int

    init(
        week: DateInterval,
        preferredUnit: UnitSystem,
        currentWeekID: UUID?,
        programDataRevision: Int,
        completedWorkoutsRevision: Int
    ) {
        self.weekStart = week.start
        self.weekEnd = week.end
        self.preferredUnit = preferredUnit
        self.currentWeekID = currentWeekID
        self.programDataRevision = programDataRevision
        self.completedWorkoutsRevision = completedWorkoutsRevision
    }
}
