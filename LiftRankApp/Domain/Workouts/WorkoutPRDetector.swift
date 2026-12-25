import Foundation

enum WorkoutPRDetector {
    struct VolumeRecord {
        let previousKilograms: Double
        let currentKilograms: Double
    }

    static func volumeRecord(
        workingSets: [WorkoutSetLog],
        history: [CompletedWorkout],
        excluding workoutID: UUID,
        before completionDate: Date,
        catalog: [TrainingExerciseCatalogItem]
    ) -> VolumeRecord? {
        let current = workingSets.reduce(0) { $0 + $1.volume(in: .kilograms) }
        guard current.isFinite, current > 0 else { return nil }
        let previous = history.lazy
            .filter { $0.id != workoutID && $0.completedAt < completionDate }
            .map { $0.totalVolume(in: .kilograms, catalog: catalog) }
            .filter { $0.isFinite && $0 >= 0 }
            .max()
        // Match the estimate comparison tolerance, with both totals calculated in kilograms.
        guard let previous, current > previous + 0.01 else { return nil }
        return VolumeRecord(previousKilograms: previous, currentKilograms: current)
    }

    struct EstimateGain: Identifiable {
        let id: UUID
        let name: String
        let previous: Double
        let current: Double
    }

    static func estimateGains(exercises: [WorkoutExerciseSnapshot], sets: [WorkoutSetLog],
                              history: [CompletedWorkout], excluding workoutID: UUID,
                              catalog: [TrainingExerciseCatalogItem]) -> [EstimateGain] {
        struct Key: Hashable {
            let exerciseID: String
            let setup: MachineLoadType?
        }
        let catalogByID = Dictionary(grouping: catalog, by: \.id)
        func bestEstimates(_ snapshots: [WorkoutExerciseSnapshot], _ logs: [WorkoutSetLog]) -> [Key: Double] {
            let grouped = Dictionary(grouping: logs.filter { $0.isComplete && !$0.isWarmup }, by: \.prescriptionID)
            var best: [Key: Double] = [:]
            for exercise in snapshots {
                let item = catalogByID[exercise.exerciseID]?.first
                guard let tracking = exercise.trackingType ?? item?.trackingType,
                      ExerciseTrackingKind(tracking) == .weightReps else { continue }
                let machine = MachineLoadType.applies(to: exercise.equipment, trackingType: tracking)
                if machine && (exercise.machineLoadType == nil || exercise.machineLoadType == .other) { continue }
                let key = Key(exerciseID: exercise.exerciseID, setup: exercise.machineLoadType)
                for set in grouped[exercise.id, default: []] {
                    guard let weight = set.weight, weight.isFinite, weight > 0,
                          let reps = set.reps, (1...10).contains(reps) else { continue }
                    let kg = MeasurementFormatting.normalizeToKilograms(weight, unit: set.recordedUnit)
                    best[key] = max(best[key, default: 0], RankingCalculator.epleyOneRepMax(weight: kg, repetitions: reps))
                }
            }
            return best
        }
        var current = bestEstimates(exercises, sets)
        guard !current.isEmpty else { return [] }
        var prior: [Key: Double] = [:]
        for workout in history where workout.id != workoutID {
            prior.merge(bestEstimates(workout.exercises, workout.sets), uniquingKeysWith: max)
        }
        return exercises.compactMap { exercise in
            let key = Key(exerciseID: exercise.exerciseID, setup: exercise.machineLoadType)
            guard let best = current.removeValue(forKey: key), let old = prior[key], best > old + 0.01 else { return nil }
            let name = exercise.exerciseName + (key.setup.map { " · \($0.rawValue)" } ?? "")
            return EstimateGain(id: exercise.id, name: name, previous: old, current: best)
        }
    }

    static func candidates(
        workoutID: UUID,
        exercises: [WorkoutExerciseSnapshot],
        sets: [WorkoutSetLog],
        existingLifts: [LiftSubmission],
        completedWorkouts: [CompletedWorkout],
        excludingCompletedWorkoutID: UUID?,
        before completionDate: Date = .now
    ) -> [WorkoutPRCandidate] {
        evaluateCandidates(
            workoutID: workoutID,
            exercises: exercises,
            sets: sets,
            existingLifts: existingLifts,
            completedWorkouts: completedWorkouts,
            excludingCompletedWorkoutID: excludingCompletedWorkoutID,
            before: completionDate
        ).candidates
    }

    static func evaluateCandidates(
        workoutID: UUID,
        exercises: [WorkoutExerciseSnapshot],
        sets: [WorkoutSetLog],
        existingLifts: [LiftSubmission],
        completedWorkouts: [CompletedWorkout],
        excludingCompletedWorkoutID: UUID?,
        before completionDate: Date
    ) -> (candidates: [WorkoutPRCandidate], nextBenchmarkAt: Date?) {
        let bestSets = bestEligibleSets(exercises: exercises, sets: sets.filter { $0.isPrivate != true })
        guard !bestSets.isEmpty else { return ([], nil) }
        var benchmarks = Benchmarks()
        var nextBenchmarkAt: Date?

        func includeDate(_ date: Date) -> Bool {
            if date < completionDate { return true }
            nextBenchmarkAt = nextBenchmarkAt.map { min($0, date) } ?? date
            return false
        }

        for workout in completedWorkouts where workout.id != workoutID && workout.id != excludingCompletedWorkoutID {
            if includeDate(workout.completedAt) {
                benchmarks.include(bestEligibleSets(exercises: workout.exercises, sets: workout.sets))
            }
        }
        for submission in submissionBenchmarks(existingLifts, workouts: completedWorkouts) {
            if includeDate(submission.date) {
                benchmarks.include(submission.key, kilograms: submission.kilograms)
            }
        }
        let candidates = bestSets.compactMap { best -> WorkoutPRCandidate? in
            let previousBest = benchmarks.previousBest(for: best.key)
            guard best.exceeds(previousBest) else { return nil }
            return WorkoutPRCandidate(
                completedWorkoutID: workoutID,
                setID: best.log.id,
                exerciseSnapshotID: best.exercise.id,
                rankingExerciseID: best.key.rankingExerciseID,
                exerciseName: best.exercise.exerciseName,
                weight: best.log.weight ?? 0,
                repetitions: best.key.repetitions,
                unit: best.log.recordedUnit,
                previousBestKilograms: previousBest
            )
        }
        .sorted {
            if $0.exerciseName != $1.exerciseName { return $0.exerciseName < $1.exerciseName }
            if $0.repetitions != $1.repetitions { return $0.repetitions < $1.repetitions }
            return $0.setID.uuidString < $1.setID.uuidString
        }
        return (candidates, nextBenchmarkAt)
    }

    static func completedRecordCount(
        workouts: [CompletedWorkout],
        existingLifts: [LiftSubmission],
        countingIn interval: DateInterval? = nil
    ) -> Int {
        guard !workouts.isEmpty else { return 0 }
        let submissions = submissionBenchmarks(existingLifts, workouts: workouts).sorted { $0.date < $1.date }
        var nextSubmission = 0
        var benchmarks = Benchmarks()
        var count = 0
        let workoutsByDate = Dictionary(grouping: workouts, by: \.completedAt)

        for date in workoutsByDate.keys.sorted() {
            while nextSubmission < submissions.count, submissions[nextSubmission].date < date {
                let submission = submissions[nextSubmission]
                benchmarks.include(submission.key, kilograms: submission.kilograms)
                nextSubmission += 1
            }

            let bestSetsByWorkout = workoutsByDate[date, default: []].map {
                bestEligibleSets(exercises: $0.exercises, sets: $0.sets)
            }
            // Workouts with the same completion time share the preceding baseline.
            if interval.map({ date >= $0.start && date < $0.end }) ?? true {
                for sets in bestSetsByWorkout {
                    for set in sets where set.exceeds(benchmarks.previousBest(for: set.key)) { count += 1 }
                }
            }
            for sets in bestSetsByWorkout { benchmarks.include(sets) }
        }
        return count
    }

    private static func bestEligibleSets(
        exercises: [WorkoutExerciseSnapshot],
        sets: [WorkoutSetLog]
    ) -> Dictionary<PRKey, EligibleSet>.Values {
        let exerciseByID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        var bestByKey: [PRKey: EligibleSet] = [:]
        for log in sets {
            guard log.isComplete,
                  !log.isWarmup,
                  let weight = log.weight,
                  let repetitions = log.reps,
                  repetitions > 0,
                  let exercise = exerciseByID[log.prescriptionID],
                  trackingKind(for: exercise) == .weightReps,
                  let rankingExerciseID = exercise.rankingExerciseID, !rankingExerciseID.isEmpty else {
                continue
            }
            let kilograms = normalizedKilograms(weight: weight, unit: log.recordedUnit)
            guard kilograms.isFinite, kilograms > 0 else { continue }
            let key = PRKey(rankingExerciseID: rankingExerciseID, repetitions: repetitions)
            let candidate = EligibleSet(
                log: log,
                exercise: exercise,
                key: key,
                weightKilograms: kilograms
            )
            if let previous = bestByKey[key], !candidate.isPreferred(to: previous) { continue }
            bestByKey[key] = candidate
        }
        return bestByKey.values
    }

    private static func submissionBenchmarks(
        _ lifts: [LiftSubmission],
        workouts: [CompletedWorkout]
    ) -> [(date: Date, key: PRKey, kilograms: Double)] {
        guard !lifts.isEmpty else { return [] }
        var linkedDates: [UUID: Date] = [:]
        for workout in workouts {
            for id in workout.linkedSubmissionIDs {
                linkedDates[id] = max(linkedDates[id] ?? workout.completedAt, workout.completedAt)
            }
        }
        return lifts.compactMap { lift in
            let kilograms = lift.normalizedWeightKilograms
            guard !lift.hasUnavailableStatus, lift.repetitions > 0, kilograms.isFinite, kilograms > 0 else { return nil }
            let date = max(lift.createdAt, lift.performedAt, linkedDates[lift.id] ?? lift.performedAt)
            return (date, PRKey(rankingExerciseID: lift.exerciseID, repetitions: lift.repetitions), kilograms)
        }
    }

    private static func trackingKind(for exercise: WorkoutExerciseSnapshot) -> ExerciseTrackingKind {
        ExerciseTrackingKind(
            exercise.trackingType ??
                MockData.trainingExerciseLibrary.first { $0.id == exercise.exerciseID }?.trackingType ??
                "Weight + Reps"
        )
    }

    private static func normalizedKilograms(weight: Double, unit: UnitSystem) -> Double {
        unit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight)
    }

    private struct PRKey: Hashable {
        var rankingExerciseID: String
        var repetitions: Int
    }

    private struct EligibleSet {
        var log: WorkoutSetLog
        var exercise: WorkoutExerciseSnapshot
        var key: PRKey
        var weightKilograms: Double

        func exceeds(_ previousBest: Double?) -> Bool {
            weightKilograms > (previousBest ?? 0)
        }

        func isPreferred(to other: Self) -> Bool {
            if weightKilograms != other.weightKilograms { return weightKilograms > other.weightKilograms }
            if log.setNumber != other.log.setNumber { return log.setNumber < other.log.setNumber }
            return log.id.uuidString < other.log.id.uuidString
        }
    }

    private struct Benchmarks {
        private var bestByMovement: [String: [Int: Double]] = [:]

        func previousBest(for key: PRKey) -> Double? {
            bestByMovement[key.rankingExerciseID]?.lazy
                .filter { $0.key >= key.repetitions }
                .map(\.value)
                .max()
        }

        mutating func include(_ setValues: Dictionary<PRKey, EligibleSet>.Values) {
            for set in setValues { include(set.key, kilograms: set.weightKilograms) }
        }

        mutating func include(_ key: PRKey, kilograms: Double) {
            let best = bestByMovement[key.rankingExerciseID]?[key.repetitions] ?? 0
            bestByMovement[key.rankingExerciseID, default: [:]][key.repetitions] = max(best, kilograms)
        }
    }
}

enum WorkoutProgressPresentation {
    static func progressPoints(
        from completedWorkouts: [CompletedWorkout],
        exerciseID: String,
        preferredUnit: UnitSystem,
        setupFilter: ExerciseHistorySetupFilter = .all
    ) -> [ExerciseProgressPoint] {
        completedWorkouts.flatMap { workout -> [ExerciseProgressPoint] in
            let targetRepsByPrescriptionID = Dictionary(uniqueKeysWithValues: workout.exercises.compactMap { exercise -> (UUID, String)? in
                guard exercise.exerciseID == exerciseID,
                      setupFilter.includes(exercise.machineLoadType) else { return nil }
                let rawTrackingType = exercise.trackingType ??
                    MockData.trainingExerciseLibrary.first { $0.id == exercise.exerciseID }?.trackingType
                guard ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps") == .weightReps else { return nil }
                return (exercise.id, exercise.targetReps)
            })
            let matchingIDs = Set(targetRepsByPrescriptionID.keys)
            return workout.sets.compactMap { set in
                guard matchingIDs.contains(set.prescriptionID),
                      set.isComplete,
                      !set.isWarmup,
                      let weight = set.weight,
                      let reps = set.reps else { return nil }

                return ExerciseProgressPoint(
                    id: set.id,
                    date: workout.completedAt,
                    weight: MeasurementFormatting.convert(weight, from: set.recordedUnit, to: preferredUnit),
                    reps: reps,
                    unit: preferredUnit,
                    workoutID: workout.id,
                    targetReps: targetRepsByPrescriptionID[set.prescriptionID]
                )
            }
        }
        .sorted { $0.date < $1.date }
    }
}
