import Foundation
import SwiftData

struct LegacyWorkoutRecordValue: Hashable {
    var id: UUID
    var exercise: String
    var workout: String
    var weight: Double
    var reps: Int
    var rpe: Int
    var performedAt: Date
}

struct WorkoutSummary: Identifiable, Hashable {
    var id: UUID
    var sessionID: UUID
    var workoutName: String
    var completedExercises: Int
    var totalExercises: Int
    var totalSets: Int
    var totalVolume: Double
    var bestSet: WorkoutSetLog?
}

struct WorkoutFeedback: Identifiable, Codable, Hashable {
    var id: UUID
    var sessionID: UUID
    var completedAt: Date
    var effort: Int
    var notes: String
}

struct WorkoutExerciseEntry: Identifiable, Codable, Hashable {
    var id: UUID
    var planID: UUID
    var week: Int
    var date: Date
    var day: String
    var workout: String
    var exercise: String
    var muscleGroup: String
    var targetSets: Int
    var targetReps: String
    var sets: [WorkoutSetEntry]
    var isDone: Bool
    var notes: String

    var bestSet: WorkoutSetEntry? {
        sets.max { ($0.weight ?? 0) < ($1.weight ?? 0) }
    }

    var volume: Double {
        sets.reduce(0) { total, set in
            total + ((set.weight ?? 0) * Double(set.reps ?? 0))
        }
    }

    var estimatedMax: Double {
        guard let bestSet, let weight = bestSet.weight else { return 0 }
        return RankingCalculator.epleyOneRepMax(weight: weight, repetitions: bestSet.reps ?? 1)
    }
}

@Model
final class PersistentLiftRecord {
    var id: UUID
    var exerciseID: String
    var exerciseName: String
    var weight: Double
    var repetitions: Int
    var performedAt: Date

    init(id: UUID, exerciseID: String, exerciseName: String, weight: Double, repetitions: Int, performedAt: Date) {
        self.id = id
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.weight = weight
        self.repetitions = repetitions
        self.performedAt = performedAt
    }
}

@Model
final class PersistentSettings {
    var id: UUID
    var preferredUnitRawValue: String
    var privateProfile: Bool
    var hideBodyweight: Bool
    var hideExactAge: Bool
    var hideLocation: Bool
    var allowComments: Bool

    init() {
        id = UUID()
        preferredUnitRawValue = UnitSystem.pounds.rawValue
        privateProfile = false
        hideBodyweight = false
        hideExactAge = false
        hideLocation = false
        allowComments = true
    }
}

@Model
final class PersistentWorkoutRecord {
    var id: UUID
    var exercise: String
    var workout: String
    var weight: Double
    var reps: Int
    var rpe: Int
    var performedAt: Date

    init(id: UUID, exercise: String, workout: String, weight: Double, reps: Int, rpe: Int, performedAt: Date) {
        self.id = id
        self.exercise = exercise
        self.workout = workout
        self.weight = weight
        self.reps = reps
        self.rpe = rpe
        self.performedAt = performedAt
    }
}

@Model
final class PersistentWorkoutState {
    var id: UUID
    var schemaVersion: Int
    var updatedAt: Date
    var payload: Data

    init(
        id: UUID = UUID(uuidString: "A9000000-0000-0000-0000-000000000001")!,
        schemaVersion: Int,
        updatedAt: Date = .now,
        payload: Data
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.payload = payload
    }
}

struct WorkoutPlanProgress {
    let plannedSets: Int
    let matchedSets: Int
    let extraSets: Int
    let unmetTargets: [String]
    var isComplete: Bool { plannedSets > 0 && unmetTargets.isEmpty }

    init(prescriptions: [WorkoutExercisePrescription], exercises: [WorkoutExerciseSnapshot], sets: [WorkoutSetLog]) {
        let workingSets = sets.filter { $0.isComplete && !$0.isWarmup }
        var matched = 0
        var unmet: [String] = []
        for prescription in prescriptions {
            let ids = Set(exercises.filter { $0.sourcePrescriptionID == prescription.id }.map(\.id))
            let count = workingSets.filter { ids.contains($0.prescriptionID) }.count
            matched += min(count, prescription.sets)
            if count < prescription.sets {
                unmet.append("\(prescription.exerciseName): \(count)/\(prescription.sets) sets")
            }
        }
        plannedSets = prescriptions.reduce(0) { $0 + $1.sets }
        matchedSets = matched
        extraSets = max(0, workingSets.count - matched)
        unmetTargets = unmet
    }
}

struct WorkoutComparison {
    struct Entry: Identifiable {
        let id: UUID
        let name: String
        let setup: String?
        let currentVolumeKilograms: Double
        let previousVolumeKilograms: Double?
        let currentSets: Int
        let previousSets: Int
        let exclusionReason: String?
    }

    private struct Key: Hashable {
        let exerciseID: String
        let setup: MachineLoadType?
    }

    let entries: [Entry]
    let added: [String]
    let omitted: [String]
    let previousOnly: [String]
    var matchedCount: Int { entries.filter { $0.exclusionReason == nil }.count }

    init(exercises: [WorkoutExerciseSnapshot], sets: [WorkoutSetLog], previous: CompletedWorkout,
         catalog: [TrainingExerciseCatalogItem]) {
        let currentSets = sets.filter { $0.isComplete && !$0.isWarmup }
        let priorSets = previous.completedWorkingSets
        let currentIDs = Set(currentSets.map(\.prescriptionID))
        let previousIDs = Set(priorSets.map(\.prescriptionID))
        let currentGroups = Dictionary(grouping: exercises.filter { currentIDs.contains($0.id) }) {
            Key(exerciseID: $0.exerciseID, setup: $0.machineLoadType)
        }
        let previousGroups = Dictionary(grouping: previous.exercises.filter { previousIDs.contains($0.id) }) {
            Key(exerciseID: $0.exerciseID, setup: $0.machineLoadType)
        }
        let currentExerciseIDs = Set(currentGroups.keys.map(\.exerciseID))
        let previousExerciseIDs = Set(previousGroups.keys.map(\.exerciseID))
        added = Set(exercises.filter { currentIDs.contains($0.id) && !previousExerciseIDs.contains($0.exerciseID) }.map(\.exerciseName)).sorted()
        omitted = Set(previous.exercises.filter { previousIDs.contains($0.id) && !currentExerciseIDs.contains($0.exerciseID) }.map(\.exerciseName)).sorted()
        entries = currentGroups.compactMap { key, group -> Entry? in
            guard let exercise = group.min(by: { $0.order < $1.order }) else { return nil }
            let ids = Set(group.map(\.id))
            let priorIDs = Set((previousGroups[key] ?? []).map(\.id))
            let logged = currentSets.filter { ids.contains($0.prescriptionID) }
            let prior = priorSets.filter { priorIDs.contains($0.prescriptionID) }
            let tracking = exercise.trackingType ?? catalog.first { $0.id == exercise.exerciseID }?.trackingType ?? "Weight + Reps"
            let isMachine = MachineLoadType.applies(to: exercise.equipment, trackingType: tracking)
            let reason: String?
            if ExerciseTrackingKind(tracking) != .weightReps {
                reason = "Volume comparison does not apply to this tracking type."
            } else if isMachine && (exercise.machineLoadType == nil || exercise.machineLoadType == .other) {
                reason = "Machine setup is not specific enough to compare."
            } else if prior.isEmpty {
                reason = previousGroups.keys.contains { $0.exerciseID == exercise.exerciseID }
                    ? "Previous workout used a different or unrecorded setup."
                    : "Added or substituted exercise; no logged match in the previous workout."
            } else {
                reason = nil
            }
            return Entry(id: exercise.id, name: exercise.exerciseName,
                         setup: isMachine ? (exercise.machineLoadType?.rawValue ?? "Setup not recorded") : nil,
                         currentVolumeKilograms: logged.reduce(0) { $0 + $1.volume(in: .kilograms) },
                         previousVolumeKilograms: reason == nil ? prior.reduce(0) { $0 + $1.volume(in: .kilograms) } : nil,
                         currentSets: logged.count, previousSets: prior.count, exclusionReason: reason)
        }.sorted { lhs, rhs in
            (exercises.firstIndex { $0.id == lhs.id } ?? 0) < (exercises.firstIndex { $0.id == rhs.id } ?? 0)
        }
        previousOnly = previousGroups.filter { currentGroups[$0.key] == nil }.values.compactMap { group in
            guard let exercise = group.first else { return nil }
            return exercise.exerciseName + (exercise.machineLoadType.map { " · \($0.rawValue)" } ?? "")
        }.sorted()
    }
}
