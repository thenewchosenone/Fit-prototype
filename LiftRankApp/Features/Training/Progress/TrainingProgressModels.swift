import Foundation

struct ExerciseProgressPoint: Identifiable, Equatable {
    let id: UUID
    let date: Date
    let weight: Double
    let reps: Int
    let unit: UnitSystem
    var workoutID: UUID? = nil
    var targetReps: String? = nil
}

struct ExerciseWorkoutPerformance {
    let workout: CompletedWorkout
    let exercise: WorkoutExerciseSnapshot
    let sets: [WorkoutSetLog]
    let trackingKind: ExerciseTrackingKind

    var completedSets: [WorkoutSetLog] { sets.filter(\.isComplete) }

    var estimatedOneRepMaxKilograms: Double? {
        guard trackingKind == .weightReps else { return nil }
        return completedSets.compactMap { set -> Double? in
            guard let reps = set.reps, (1...10).contains(reps),
                  let weight = set.weight, weight.isFinite, weight > 0 else { return nil }
            return RankingCalculator.epleyOneRepMax(
                weight: MeasurementFormatting.normalizeToKilograms(weight, unit: set.recordedUnit),
                repetitions: reps
            )
        }.max()
    }

    var prescribedReps: ClosedRange<Int>? {
        ExerciseProgressSeries.repRangeBounds(exercise.targetReps)
    }

    func matchesPrescription(of other: Self) -> Bool {
        let sameSession = workout.sourceSessionID != nil && workout.sourceSessionID == other.workout.sourceSessionID
        let sameWorkout = workout.name == other.workout.name && workout.sourcePlanID == other.workout.sourcePlanID
        return (sameSession || sameWorkout) && exercise.exerciseID == other.exercise.exerciseID
            && trackingKind == other.trackingKind && exercise.machineLoadType == other.exercise.machineLoadType
            && exercise.targetSets == other.exercise.targetSets && prescribedReps != nil && prescribedReps == other.prescribedReps
    }

    func change(from previous: Self) -> ExercisePerformanceChange {
        let before = previous.completedSets
        let after = completedSets
        let pairs = Array(zip(before, after))
        guard trackingKind == previous.trackingKind, exercise.exerciseID == previous.exercise.exerciseID,
              exercise.machineLoadType == previous.exercise.machineLoadType,
              !before.isEmpty, before.count == after.count,
              previous.hasCompleteSequence(before), hasCompleteSequence(after),
              pairs.allSatisfy({ ($0.reps ?? 0) > 0 && ($1.reps ?? 0) > 0 })
        else { return .differentSets }

        var loadChanges: [Double] = []
        if trackingKind == .weightReps {
            for (old, new) in pairs {
                guard let oldWeight = old.weight, oldWeight.isFinite, oldWeight >= 0,
                      let newWeight = new.weight, newWeight.isFinite, newWeight >= 0 else { return .differentSets }
                let change = MeasurementFormatting.normalizeToKilograms(newWeight, unit: new.recordedUnit)
                    - MeasurementFormatting.normalizeToKilograms(oldWeight, unit: old.recordedUnit)
                loadChanges.append(abs(change) < 0.01 ? 0 : change)
            }
        }
        let repChanges = pairs.map { ($1.reps ?? 0) - ($0.reps ?? 0) }
        if loadChanges.allSatisfy({ $0 == 0 }) {
            return .reps(repChanges.reduce(0, +), atSameLoad: trackingKind == .weightReps)
        }
        if loadChanges.allSatisfy({ $0 >= 0 }), repChanges.allSatisfy({ $0 >= 0 }) {
            return .higherLoad(sameReps: repChanges.allSatisfy { $0 == 0 })
        }
        if loadChanges.allSatisfy({ $0 <= 0 }), repChanges.allSatisfy({ $0 <= 0 }) {
            return .lowerLoad(sameReps: repChanges.allSatisfy { $0 == 0 })
        }
        return .differentSets
    }

    func effortComparison(with previous: Self) -> String {
        let before = previous.completedSets
        let after = completedSets
        let efforts = (before + after).compactMap(\.rpe).filter { (1...10).contains($0) }
        guard efforts.count == before.count + after.count else { return "RPE incomplete or unrecorded" }
        guard !before.isEmpty, before.count == after.count,
              previous.hasCompleteSequence(before), hasCompleteSequence(after) else { return "RPE recorded for different sets" }
        return zip(before, after).allSatisfy { abs(($0.rpe ?? 0) - ($1.rpe ?? 0)) <= 1 }
            ? "Similar recorded RPE" : "Different recorded RPE"
    }

    private func hasCompleteSequence(_ completed: [WorkoutSetLog]) -> Bool {
        sets.allSatisfy(\.isComplete) && completed.count >= exercise.targetSets
            && Set(completed.map(\.setNumber)).count == completed.count
    }
}

extension Array where Element == ExerciseWorkoutPerformance {
    var periodComparison: (earlier: Element, latest: Element)? {
        let calendar = Calendar.current
        guard let first, let last,
              !calendar.isDate(first.workout.completedAt, inSameDayAs: last.workout.completedAt),
              let earlier = self.last(where: { calendar.isDate(first.workout.completedAt, inSameDayAs: $0.workout.completedAt) })
        else { return nil }
        return (earlier, last)
    }
}

enum ExercisePerformanceChange: Equatable {
    case reps(Int, atSameLoad: Bool)
    case higherLoad(sameReps: Bool)
    case lowerLoad(sameReps: Bool)
    case differentSets

    var title: String {
        switch self {
        case .reps(let change, _) where change > 0: "+\(change) reps"
        case .reps(let change, _) where change < 0: "\(change) reps"
        case .reps: "Same total reps"
        case .higherLoad: "Higher load"
        case .lowerLoad: "Lower load"
        case .differentSets: "Review sets"
        }
    }

    var detail: String {
        switch self {
        case .reps(_, let atSameLoad): atSameLoad ? "At matching loads" : "Total across working sets"
        case .higherLoad(let sameReps): sameReps ? "Same reps set by set" : "Reps held or increased"
        case .lowerLoad(let sameReps): sameReps ? "Same reps set by set" : "Reps held or decreased"
        case .differentSets: "Set results differ"
        }
    }
}

struct TierHistoryPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let kg: Double
}

struct WeeklyPoint: Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let day: String
    let count: Int
    let volume: Double
}

struct HomeWeeklySummary: Equatable {
    let points: [WeeklyPoint]
    let completedWorkoutCount: Int
    let plannedWorkoutCount: Int
    let completedSetCount: Int
    let volume: Double
    let duration: TimeInterval

    var completedTrainingDayCount: Int {
        points.filter { $0.count > 0 }.count
    }
}

struct TrainingRecoverySummary: Equatable {
    let muscle: ExerciseMuscleRegion
    let setCount: Int
    let hoursSinceTraining: Int
}

struct TrainingAttentionInsight: Identifiable {
    let id: String
    let title: String
    let evidence: String
    let nextStep: String
}

struct MuscleTrainingWeek: Equatable {
    let weekStart: Date
    let weekEnd: Date
    let historyStart: Date?
    let counts: [ExerciseMuscleRegion: Int]
    let secondaryCounts: [ExerciseMuscleRegion: Int]
    let trainingDays: [ExerciseMuscleRegion: Int]
    let completedSetCount: Int
    let trainingDayCount: Int

    var hasHistory: Bool { historyStart.map { $0 < weekEnd } ?? false }
    var hasFullHistory: Bool { historyStart.map { $0 <= weekStart } ?? false }
}

struct MuscleTrainingContribution: Identifiable {
    var id: String { "\(workout.id)-\(exercise.id)" }
    let workout: CompletedWorkout
    let exercise: WorkoutExerciseSnapshot
    let sets: [WorkoutSetLog]
    let isPrimary: Bool
    let trackingKind: ExerciseTrackingKind
}

struct PlannedMuscleWorkload {
    var plannedSets = 0
    var completedSets = 0
    var trainingDays = Set<Date>()
}

struct CompletedWorkoutPresentation {
    let workout: CompletedWorkout
    let exercises: [WorkoutExerciseSnapshot]
    let completedSetsByExercise: [UUID: [WorkoutSetLog]]
    let trackingKinds: [String: ExerciseTrackingKind]
}

enum ExerciseProgressSeries {
    static func dailyHighestRepetitions(
        from points: [ExerciseProgressPoint],
        calendar: Calendar = .current
    ) -> [ExerciseProgressPoint] {
        Dictionary(grouping: points.filter { $0.reps > 0 }) { calendar.startOfDay(for: $0.date) }
            .compactMap { day, points in
                guard let best = points.max(by: { $0.reps == $1.reps ? $0.date < $1.date : $0.reps < $1.reps }) else { return nil }
                return ExerciseProgressPoint(id: best.id, date: day, weight: 0, reps: best.reps, unit: best.unit, workoutID: best.workoutID)
            }
            .sorted { $0.date < $1.date }
    }

    static func dailyHighest(
        from points: [ExerciseProgressPoint],
        calendar: Calendar = .current
    ) -> [ExerciseProgressPoint] {
        Dictionary(grouping: points) { calendar.startOfDay(for: $0.date) }
            .compactMap { day, dailyPoints in
                guard let best = dailyPoints.max(by: { lhs, rhs in
                    let lhsKilograms = MeasurementFormatting.normalizeToKilograms(lhs.weight, unit: lhs.unit)
                    let rhsKilograms = MeasurementFormatting.normalizeToKilograms(rhs.weight, unit: rhs.unit)
                    if lhsKilograms == rhsKilograms { return lhs.reps < rhs.reps }
                    return lhsKilograms < rhsKilograms
                }) else { return nil }
                return ExerciseProgressPoint(
                    id: best.id,
                    date: day,
                    weight: best.weight,
                    reps: best.reps,
                    unit: best.unit,
                    workoutID: best.workoutID,
                    targetReps: best.targetReps
                )
            }
            .sorted { $0.date < $1.date }
    }

    static func dailyHighestEstimatedOneRepMax(
        from points: [ExerciseProgressPoint],
        calendar: Calendar = .current
    ) -> [ExerciseProgressPoint] {
        let eligible = points.filter { $0.weight.isFinite && $0.weight > 0 && (1...10).contains($0.reps) }
        return Dictionary(grouping: eligible) { calendar.startOfDay(for: $0.date) }
            .compactMap { day, dailyPoints in
                guard let best = dailyPoints.max(by: { lhs, rhs in
                    estimatedOneRepMax(lhs) < estimatedOneRepMax(rhs)
                }) else { return nil }
                return ExerciseProgressPoint(
                    id: best.id,
                    date: day,
                    weight: best.weight,
                    reps: best.reps,
                    unit: best.unit,
                    workoutID: best.workoutID,
                    targetReps: best.targetReps
                )
            }
            .sorted { $0.date < $1.date }
    }

    static func estimatedOneRepMax(_ point: ExerciseProgressPoint) -> Double {
        let kilograms = MeasurementFormatting.normalizeToKilograms(point.weight, unit: point.unit)
        return RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: point.reps)
    }

    static func repRangeBounds(_ target: String) -> ClosedRange<Int>? {
        let normalizedTarget = target.replacingOccurrences(of: "–", with: "-")
        let components = normalizedTarget.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count <= 2,
              components.count == 1 || !components[1].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let bounds = components[0].split(separator: "-", omittingEmptySubsequences: false)
        guard let first = bounds.first,
              let lower = Int(first.trimmingCharacters(in: .whitespaces)), bounds.count <= 2,
              let upper = Int((bounds.last ?? first).trimmingCharacters(in: .whitespaces)),
              lower > 0, upper >= lower else { return nil }
        return lower...upper
    }
}


struct TrainingRecapSummary: Equatable {
    let workoutCount: Int
    let trainingDayCount: Int
    let workingSetCount: Int
    let duration: TimeInterval
    let volumeKilograms: Double
    var exerciseCount: Int = 0
    var exerciseSetCounts: [String: Int] = [:]

    var averageWorkoutDuration: TimeInterval { workoutCount > 0 ? duration / Double(workoutCount) : 0 }
    var averageSetsPerWorkout: Double { workoutCount > 0 ? Double(workingSetCount) / Double(workoutCount) : 0 }
}
