import Foundation
import CryptoKit

struct WorkoutSetEntry: Identifiable, Codable, Hashable {
    var id: UUID
    var weight: Double?
    var reps: Int?
    var rpe: Int?
}

enum WorkoutScheduleMode: String, CaseIterable, Identifiable {
    case weekdays = "Fixed weekdays"
    case inOrder = "In order"
    case flexible = "Flexible days"

    var id: String { rawValue }
    var explanation: String {
        switch self {
        case .weekdays: return "Assign workouts to specific days of the week."
        case .inOrder: return "Train whenever you can, following the workout order."
        case .flexible: return "Choose any workout when you train. No fixed days or required order."
        }
    }
}

struct WorkoutPlan: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date
    var goal: String = "Build strength and muscle"
    var notes: String = ""
    var isActive: Bool = true
    var queueEnabled: Bool = false
    var queuedSessionIDs: [UUID] = []
    var allowsAnyOrder: Bool = false
    var scheduleMode: WorkoutScheduleMode {
        queueEnabled ? (allowsAnyOrder ? .flexible : .inOrder) : .weekdays
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, createdAt, goal, notes, isActive, queueEnabled, queuedSessionIDs, allowsAnyOrder
    }

    init(
        id: UUID,
        name: String,
        createdAt: Date,
        goal: String = "Build strength and muscle",
        notes: String = "",
        isActive: Bool = true,
        queueEnabled: Bool = false,
        queuedSessionIDs: [UUID] = [],
        allowsAnyOrder: Bool = false
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.goal = goal
        self.notes = notes
        self.isActive = isActive
        self.queueEnabled = queueEnabled
        self.queuedSessionIDs = queuedSessionIDs
        self.allowsAnyOrder = allowsAnyOrder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        goal = try container.decodeIfPresent(String.self, forKey: .goal) ?? "Build strength and muscle"
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        queueEnabled = try container.decodeIfPresent(Bool.self, forKey: .queueEnabled) ?? false
        queuedSessionIDs = try container.decodeIfPresent([UUID].self, forKey: .queuedSessionIDs) ?? []
        allowsAnyOrder = try container.decodeIfPresent(Bool.self, forKey: .allowsAnyOrder) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(goal, forKey: .goal)
        try container.encode(notes, forKey: .notes)
        try container.encode(isActive, forKey: .isActive)
        try container.encode(queueEnabled, forKey: .queueEnabled)
        try container.encode(queuedSessionIDs, forKey: .queuedSessionIDs)
        try container.encode(allowsAnyOrder, forKey: .allowsAnyOrder)
    }
}

enum WorkoutProgressionMethod: String, CaseIterable, Codable, Hashable, Identifiable {
    case rirRepRange = "RIR + Rep Range"
    case adaptive = "Adaptive Rep Range"
    case linear = "Beginner Linear Progression"
    case percentage = "Percentage"
    case fixed = "Fixed Sets + Reps"

    var id: String { rawValue }

    var guidance: String {
        switch self {
        case .adaptive:
            "RIR is reps left; RPE is effort out of 10. Choose your first weight and log every working set. Matching workouts in this plan guide the next load: add 1 kg or 2.5 lb when all sets reach the top of the range at the target effort; reduce about 5% after missing minimum reps; otherwise hold. Incomplete sets or missing RPE never trigger an increase. Mixed loads and timed exercises need manual load selection."
        case .linear:
            "Choose a conservative first weight. Complete every working set and rep to add 2.5 kg or 5 lb at the next occurrence of that lift. After a missed rep target, repeat the weight. Three consecutive completed attempts that miss reps at the same weight trigger a reset of about 10%. Incomplete or mixed-load sessions do not trigger increases or resets. Weeks 4, 8, and 12 use lighter loads and do not count toward progression. RPE is optional."
        case .rirRepRange:
            "Reps in reserve (RIR) means how many more reps you could complete with good form. Choose and adjust your own working weights."
        case .percentage:
            "Working weights follow the weekly percentage of your training max. Update your training max manually as needed."
        case .fixed:
            "Follow the prescribed sets and reps, choosing your own working weights."
        }
    }
}

enum WorkoutAdaptiveProgression {
    static func restSeconds(base: Int, rpe: Int?) -> Int {
        guard base > 0, let rpe, (1...10).contains(rpe) else { return base }
        if rpe >= 9 { return base + 30 }
        if rpe <= 6 { return max(min(base, 30), base - 15) }
        return base
    }

    static func loadKilograms(for exercise: WorkoutExerciseSnapshot, sets: [WorkoutSetLog], unit: UnitSystem) -> Double? {
        let parts = exercise.targetReps.split(separator: "-", omittingEmptySubsequences: false)
        let bounds = parts.compactMap { Int($0) }
        guard (1...2).contains(bounds.count), bounds.count == parts.count,
              let minimum = bounds.first, let maximum = bounds.last, minimum > 0, maximum >= minimum,
              exercise.targetSets > 0 else { return nil }
        guard let performance = workingPerformance(for: exercise, sets: sets) else { return nil }
        let load = performance.loadKilograms
        let completed = performance.sets
        let step = unit == .kilograms ? 1.0 : RankingCalculator.poundsToKilograms(2.5)
        if completed.contains(where: { ($0.reps ?? 0) < minimum }) {
            return min(load, max(step, (load * 0.95 / step).rounded(.down) * step))
        }
        if performance.allSetsComplete, let rir = exercise.targetRIR,
           completed.allSatisfy({ ($0.reps ?? 0) >= maximum && $0.rpe.map { (1...10).contains($0) && $0 <= 10 - rir } == true }) {
            return load + step
        }
        return load
    }

    static func linearLoadKilograms(
        history: [(exercise: WorkoutExerciseSnapshot, sets: [WorkoutSetLog])],
        unit: UnitSystem,
        isDeload: Bool
    ) -> Double? {
        guard let latest = history.first, let goal = Int(latest.exercise.targetReps), goal > 0,
              let performance = workingPerformance(for: latest.exercise, sets: latest.sets) else { return nil }
        let load = performance.loadKilograms
        if isDeload { return load * 0.9 }
        guard performance.allSetsComplete else { return load }
        let step = unit == .kilograms ? 2.5 : RankingCalculator.poundsToKilograms(5)
        if performance.sets.allSatisfy({ ($0.reps ?? 0) >= goal }) { return load + step }
        var stalls = 0
        for attempt in history.prefix(3) {
            guard attempt.exercise.targetReps == latest.exercise.targetReps,
                  attempt.exercise.targetSets == latest.exercise.targetSets,
                  let prior = workingPerformance(for: attempt.exercise, sets: attempt.sets),
                  prior.allSetsComplete, abs(prior.loadKilograms - load) < 0.01,
                  prior.sets.contains(where: { ($0.reps ?? 0) < goal }) else { break }
            stalls += 1
        }
        return stalls == 3 ? min(load, max(step, (load * 0.9 / step).rounded(.down) * step)) : load
    }

    private static func workingPerformance(
        for exercise: WorkoutExerciseSnapshot,
        sets: [WorkoutSetLog]
    ) -> (loadKilograms: Double, sets: [WorkoutSetLog], allSetsComplete: Bool)? {
        guard exercise.targetSets > 0 else { return nil }
        let completed = sets.filter {
            $0.prescriptionID == exercise.id && !$0.isWarmup && $0.isComplete && (1...exercise.targetSets).contains($0.setNumber)
        }
        let loads = completed.compactMap { log -> Double? in
            guard let weight = log.weight, weight.isFinite, weight > 0, let reps = log.reps, reps >= 0 else { return nil }
            return log.recordedUnit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight)
        }
        guard let load = loads.first, loads.count == completed.count,
              loads.allSatisfy({ abs($0 - load) < 0.01 }) else { return nil }
        return (load, completed, completed.count == exercise.targetSets && Set(completed.map(\.setNumber)).count == exercise.targetSets)
    }
}

enum WorkoutProgramCategory: String, CaseIterable, Codable, Hashable, Identifiable {
    case bodybuilding = "Bodybuilding"
    case powerlifting = "Powerlifting"
    case cablesOnly = "Cables Only"
    case freeWeightsOnly = "Free Weights Only"
    case general = "General"

    var id: String { rawValue }
}

enum WorkoutProgramLevel: String, CaseIterable, Codable, Hashable, Identifiable {
    case beginner = "Beginner"
    case intermediate = "Intermediate"
    case intermediateAdvanced = "Intermediate–Advanced"
    case advanced = "Advanced"

    var id: String { rawValue }
}

struct WorkoutProgramExerciseTemplate: Codable, Hashable {
    var exerciseID: String
    var sets: Int
    var reps: String
    var restSeconds: Int
    var notes: String = ""
    var substitutionExerciseIDs: [String] = []
}

struct WorkoutProgramSessionTemplate: Codable, Hashable {
    var dayIndex: Int
    var name: String
    var exercises: [WorkoutProgramExerciseTemplate]
}

struct WorkoutProgramTemplate: Identifiable, Codable, Hashable {
    var id: String
    var version: Int
    var name: String
    var summary: String
    var category: WorkoutProgramCategory
    var level: WorkoutProgramLevel
    var daysPerWeek: Int
    var defaultProgression: WorkoutProgressionMethod
    var sessions: [WorkoutProgramSessionTemplate]
    var requiredTrainingMaxExerciseIDs: [String]

    var availableProgressionMethods: [WorkoutProgressionMethod] {
        if defaultProgression == .linear { return [.linear, .fixed] }
        return WorkoutProgressionMethod.allCases.filter {
            $0 != .linear && ($0 != .percentage || !requiredTrainingMaxExerciseIDs.isEmpty)
        }
    }

    func acceptsProgression(_ method: WorkoutProgressionMethod, trainingMaxKilograms: [String: Double]) -> Bool {
        availableProgressionMethods.contains(method) &&
            trainingMaxKilograms.values.allSatisfy { $0.isFinite && $0 >= 0 } &&
            (method != .percentage || requiredTrainingMaxExerciseIDs.allSatisfy { (trainingMaxKilograms[$0] ?? 0) > 0 })
    }
}

struct WorkoutPlanProgressionSettings: Identifiable, Codable, Hashable {
    var id: UUID { planID }
    var planID: UUID
    var sourceTemplateID: String
    var sourceTemplateVersion: Int
    var startedAt: Date
    var scheduledWeekdays: [Int]
    var method: WorkoutProgressionMethod
    var preferredUnit: UnitSystem
    var trainingMaxKilograms: [String: Double]
}

struct WorkoutPhase: Identifiable, Codable, Hashable {
    var id: UUID
    var planID: UUID
    var name: String
    var order: Int
    var goal: String
    var durationWeeks: Int
}

struct WorkoutWeek: Identifiable, Codable, Hashable {
    var id: UUID
    var planID: UUID
    var phaseID: UUID
    var weekNumber: Int
    var title: String
    var notes: String
}

enum WorkoutSessionOutcome: String, Codable, Hashable {
    case skipped
    case rest
}

struct WorkoutSession: Identifiable, Codable, Hashable {
    var id: UUID
    var weekID: UUID
    var day: String
    var name: String
    var order: Int
    var notes: String
    var outcome: WorkoutSessionOutcome? = nil
}

struct WorkoutExercisePrescription: Identifiable, Codable, Hashable {
    var id: UUID
    var sessionID: UUID
    var exerciseID: String
    var exerciseName: String
    var bodyPart: String
    var equipment: String
    var sets: Int
    var reps: String
    var restSeconds: Int
    var order: Int
    var notes: String
    var substitutionExerciseIDs: [String]? = nil
    var muscleProfile: ExerciseMuscleProfile? = nil
    var targetRIR: Int? = nil
    var trainingMaxPercentage: Double? = nil
    var targetLoadKilograms: Double? = nil
    var supersetGroup: String? = nil
    var supersetRestSeconds: Int? = nil
}

enum WorkoutPrescriptionEditScope: String, CaseIterable, Hashable, Identifiable {
    case thisWorkout = "This workout"
    case matchingWorkouts = "All matching workouts"
    case futureWeeks = "This and future weeks"

    var id: String { rawValue }
}

enum WorkoutSource: String, Codable, Hashable {
    case planned
    case freestyle
    case legacyImport
}

struct WorkoutExerciseSnapshot: Identifiable, Codable, Hashable {
    var id: UUID
    var sourcePrescriptionID: UUID?
    var exerciseID: String
    var exerciseName: String
    var bodyPart: String
    var equipment: String
    var targetSets: Int
    var targetReps: String
    var restSeconds: Int
    var order: Int
    var notes: String
    var substitutionExerciseIDs: [String]? = nil
    var rankingExerciseID: String?
    var muscleProfile: ExerciseMuscleProfile? = nil
    var targetRIR: Int? = nil
    var trainingMaxPercentage: Double? = nil
    var targetLoadKilograms: Double? = nil
    var substitutedFromExerciseID: String? = nil
    var substitutedFromExerciseName: String? = nil
    var demonstrationMediaID: String? = nil
    var trackingType: String? = nil
    var supersetGroup: String? = nil
    var supersetRestSeconds: Int? = nil
    var machineLoadType: MachineLoadType? = nil

    var fallbackCatalogExercise: TrainingExerciseCatalogItem {
        TrainingExerciseCatalogItem(
            id: exerciseID,
            name: exerciseName,
            bodyPart: bodyPart,
            workoutCategory: bodyPart,
            defaultSets: targetSets,
            defaultReps: targetReps,
            symbolName: "figure.strengthtraining.traditional",
            equipment: equipment,
            muscleProfile: muscleProfile,
            rankingExerciseID: rankingExerciseID
        )
    }
}

enum MachineLoadType: String, Codable, CaseIterable, Identifiable {
    case plateLoaded = "Plate-loaded"
    case stackLoaded = "Stack-loaded"
    case other = "Other"

    var id: String { rawValue }

    static func applies(to equipment: String, trackingType: String) -> Bool {
        ExerciseTrackingKind(trackingType).requiresWeight &&
            (equipment.localizedCaseInsensitiveContains("machine") ||
             equipment.localizedCaseInsensitiveContains("cable") ||
             ["leg press", "leg curl", "hack squat", "leg extension"].contains(equipment.lowercased()))
    }
}

struct ActiveWorkoutState: Identifiable, Codable, Hashable {
    var id: UUID
    var source: WorkoutSource
    var sourceSessionID: UUID?
    var sourcePlanID: UUID?
    var sourceWeekID: UUID?
    var name: String
    var dayLabel: String
    var startedAt: Date
    var historyDate: Date? = nil
    var pausedAt: Date?
    var accumulatedPausedTime: TimeInterval
    var gymID: UUID?
    var bodyweight: Double?
    var unit: UnitSystem
    var exercises: [WorkoutExerciseSnapshot]
    var automaticRestTimerEnabled: Bool
    var restTimerEndsAt: Date?
    var restTimerExerciseID: UUID?

    func elapsedDuration(at date: Date = .now) -> TimeInterval {
        let effectiveEnd = pausedAt ?? date
        return max(0, effectiveEnd.timeIntervalSince(startedAt) - accumulatedPausedTime)
    }

    func historyCompletionDate(at date: Date) -> Date? {
        guard let historyDate else { return nil }
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        guard let day = calendar.dateInterval(of: .day, for: historyDate),
              let completion = calendar.date(
                bySettingHour: time.hour ?? 12, minute: time.minute ?? 0, second: time.second ?? 0, of: historyDate
              ) else { return nil }
        // Keep a backdated workout's sets on the selected day when the timer crosses midnight.
        let duration = elapsedDuration(at: date)
        guard duration < day.duration else { return completion }
        return max(completion, day.start.addingTimeInterval(duration))
    }
}

enum WorkoutSetCompletionSource: String, Codable, Hashable {
    case manual
    case automatic
}

struct WorkoutSetLog: Identifiable, Codable, Hashable {
    var id: UUID
    var prescriptionID: UUID
    var performedAt: Date
    var setNumber: Int
    var weight: Double?
    var reps: Int?
    var rpe: Int?
    var isWarmup: Bool
    var isComplete: Bool
    var workoutID: UUID? = nil
    var recordedUnit: UnitSystem = .pounds
    var completionSource: WorkoutSetCompletionSource? = nil
    var hasTriggeredRestTimer = false
    var suppressAutoCompletion = false
    // Preserve the web snapshot. Later privacy overrides are authoritative on the server.
    var isPrivate: Bool? = nil

    var volume: Double {
        guard isComplete else { return 0 }
        return (weight ?? 0) * Double(reps ?? 0)
    }

    func volume(in unit: UnitSystem) -> Double {
        guard isComplete, let weight, let reps else { return 0 }
        return MeasurementFormatting.convert(weight, from: recordedUnit, to: unit) * Double(reps)
    }
}

struct CompletedWorkout: Identifiable, Codable, Hashable {
    var id: UUID
    var source: WorkoutSource
    var sourceSessionID: UUID?
    var sourcePlanID: UUID?
    var name: String
    var dayLabel: String
    var startedAt: Date
    var completedAt: Date
    var duration: TimeInterval
    var effort: Int // 0 means unrecorded; 1–5 is the user's workout effort.
    var notes: String
    var gymID: UUID?
    var bodyweight: Double?
    var unit: UnitSystem
    var exercises: [WorkoutExerciseSnapshot]
    var sets: [WorkoutSetLog]
    var linkedSubmissionIDs: [UUID]
    // Older history has no sharing decision and remains private.
    var isPublic: Bool? = false

    var exercisesWithCompletedWorkingSets: [WorkoutExerciseSnapshot] {
        let completedPrescriptionIDs = Set(completedWorkingSets.map(\.prescriptionID))
        return exercises.filter { completedPrescriptionIDs.contains($0.id) }
    }

    var completedWorkingSets: [WorkoutSetLog] {
        sets.filter { $0.isComplete && !$0.isWarmup }
    }

    static func lastRecordedMachineSetup(
        for exerciseID: String,
        planID: UUID?,
        before cutoff: Date,
        history: [CompletedWorkout]
    ) -> (type: MachineLoadType, date: Date)? {
        history.lazy.filter { $0.sourcePlanID == planID && $0.completedAt < cutoff }
            .compactMap { workout -> (type: MachineLoadType, date: Date)? in
                for exercise in workout.exercises where exercise.exerciseID == exerciseID {
                    if let type = exercise.machineLoadType,
                       workout.sets.contains(where: { $0.prescriptionID == exercise.id && $0.isComplete && !$0.isWarmup }) {
                        return (type, workout.completedAt)
                    }
                }
                return nil
            }
            .max { $0.date < $1.date }
    }

    func totalVolume(in unit: UnitSystem, catalog: [TrainingExerciseCatalogItem]) -> Double {
        completedWorkingSets.reduce(0) { total, set in
            guard trackingKind(for: set, catalog: catalog) == .weightReps else { return total }
            return total + set.volume(in: unit)
        }
    }

    private func trackingKind(for set: WorkoutSetLog, catalog: [TrainingExerciseCatalogItem]) -> ExerciseTrackingKind {
        guard let exercise = exercises.first(where: { $0.id == set.prescriptionID }) else { return .weightReps }
        let rawTrackingType = exercise.trackingType ??
            catalog.first(where: { $0.id == exercise.exerciseID })?.trackingType
        return ExerciseTrackingKind(rawTrackingType ?? "Weight + Reps")
    }
}

struct WorkoutPlanDocument: Identifiable, Codable, Hashable {
    var id: UUID
    var ownerID: UUID
    var revision: Int
    var name: String
    var payload: Data
    var updatedAt: Date
    var conflictOfRevision: Int? = nil
    var isConflictCopy: Bool = false
    var isSeededDemoData: Bool = false

    func conflictCopy(expectedRevision: Int) throws -> WorkoutPlanDocument {
        let payload = try JSONDecoder().decode(WorkoutPlanSyncPayload.self, from: payload).canonicalized
        guard Set(payload.phases.map(\.id)).count == payload.phases.count,
              Set(payload.weeks.map(\.id)).count == payload.weeks.count,
              Set(payload.sessions.map(\.id)).count == payload.sessions.count else {
            throw LiftRankServiceError.invalidInput("This plan contains duplicate entries and could not be synced.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var seed = Data("\(ownerID):\(id):\(expectedRevision):".utf8)
        seed.append(try encoder.encode(payload))
        var sequence = 0
        func nextID() -> UUID {
            sequence += 1
            let bytes = Array(SHA256.hash(data: seed + Data(":\(sequence)".utf8)).prefix(16))
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }
        let copyID = nextID()
        let copy = payload.conflictCopy(documentID: copyID, makeUUID: nextID)
        return WorkoutPlanDocument(
            id: copyID, ownerID: ownerID, revision: 1, name: copy.plan.name,
            payload: try encoder.encode(copy), updatedAt: .now,
            conflictOfRevision: expectedRevision, isConflictCopy: true
        )
    }
}

struct WorkoutPlanSyncPayload: Codable, Hashable {
    var plan: WorkoutPlan
    var phases: [WorkoutPhase]
    var weeks: [WorkoutWeek]
    var sessions: [WorkoutSession]
    var prescriptions: [WorkoutExercisePrescription]
    var progression: WorkoutPlanProgressionSettings?
}

enum WorkoutSyncResult: Codable, Hashable {
    case saved(WorkoutPlanDocument)
    case conflict(server: WorkoutPlanDocument, localCopy: WorkoutPlanDocument)
}

extension WorkoutPlanSyncPayload {
    var canonicalized: WorkoutPlanSyncPayload {
        var value = self
        value.phases.sort { $0.id.uuidString < $1.id.uuidString }
        value.weeks.sort { $0.id.uuidString < $1.id.uuidString }
        value.sessions.sort { $0.id.uuidString < $1.id.uuidString }
        value.prescriptions.sort { $0.id.uuidString < $1.id.uuidString }
        return value
    }

    var conflictBaseName: String {
        var name = plan.name
        while name.hasSuffix(" (Conflict copy)") { name.removeLast(" (Conflict copy)".count) }
        return name
    }

    var conflictCopyName: String {
        String(conflictBaseName.prefix(120 - " (Conflict copy)".count)) + " (Conflict copy)"
    }

    // Ignore only the IDs and inactive flag introduced by copying. All training
    // content, ordering, dates, queues, and progression settings must still match.
    var duplicateComparisonPayload: WorkoutPlanSyncPayload? {
        let phaseIDs = Set(phases.map(\.id))
        let weekIDs = Set(weeks.map(\.id))
        let sessionIDs = Set(sessions.map(\.id))
        guard phaseIDs.count == phases.count, weekIDs.count == weeks.count,
              sessionIDs.count == sessions.count, Set(prescriptions.map(\.id)).count == prescriptions.count,
              phases.allSatisfy({ $0.planID == plan.id }),
              weeks.allSatisfy({ $0.planID == plan.id && phaseIDs.contains($0.phaseID) }),
              sessions.allSatisfy({ weekIDs.contains($0.weekID) }),
              prescriptions.allSatisfy({ sessionIDs.contains($0.sessionID) }),
              plan.queuedSessionIDs.allSatisfy({ sessionIDs.contains($0) }),
              progression == nil || progression?.planID == plan.id,
              Set(phases.map(\.order)).count == phases.count,
              Set(weeks.map { "\($0.phaseID):\($0.weekNumber)" }).count == weeks.count,
              Set(sessions.map { "\($0.weekID):\($0.order)" }).count == sessions.count,
              Set(prescriptions.map { "\($0.sessionID):\($0.order)" }).count == prescriptions.count
        else { return nil }

        var value = self
        value.phases.sort { $0.order < $1.order }
        let phaseOrder = Dictionary(uniqueKeysWithValues: value.phases.enumerated().map { ($0.element.id, $0.offset) })
        value.weeks.sort { (phaseOrder[$0.phaseID]!, $0.weekNumber) < (phaseOrder[$1.phaseID]!, $1.weekNumber) }
        let weekOrder = Dictionary(uniqueKeysWithValues: value.weeks.enumerated().map { ($0.element.id, $0.offset) })
        value.sessions.sort { (weekOrder[$0.weekID]!, $0.order) < (weekOrder[$1.weekID]!, $1.order) }
        let sessionOrder = Dictionary(uniqueKeysWithValues: value.sessions.enumerated().map { ($0.element.id, $0.offset) })
        value.prescriptions.sort { (sessionOrder[$0.sessionID]!, $0.order) < (sessionOrder[$1.sessionID]!, $1.order) }
        var sequence: UInt64 = 0
        func nextID() -> UUID {
            sequence += 1
            return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llx", sequence))!
        }
        var comparison = value.conflictCopy(documentID: nextID(), makeUUID: nextID)
        comparison.plan.name = conflictBaseName
        return comparison
    }

    func conflictCopy(documentID: UUID, makeUUID: () -> UUID = UUID.init) -> WorkoutPlanSyncPayload {
        let payload = self
        let phaseIDs = Dictionary(uniqueKeysWithValues: payload.phases.map { ($0.id, makeUUID()) })
        let weekIDs = Dictionary(uniqueKeysWithValues: payload.weeks.map { ($0.id, makeUUID()) })
        let sessionIDs = Dictionary(uniqueKeysWithValues: payload.sessions.map { ($0.id, makeUUID()) })
        var plan = payload.plan
        plan.id = documentID
        plan.name = conflictCopyName
        plan.isActive = false
        plan.queuedSessionIDs = plan.queuedSessionIDs.compactMap { sessionIDs[$0] }
        let phases = payload.phases.map { value -> WorkoutPhase in
            var copy = value
            copy.id = phaseIDs[value.id]!
            copy.planID = documentID
            return copy
        }
        let weeks = payload.weeks.map { value -> WorkoutWeek in
            var copy = value
            copy.id = weekIDs[value.id]!
            copy.planID = documentID
            copy.phaseID = phaseIDs[value.phaseID] ?? value.phaseID
            return copy
        }
        let sessions = payload.sessions.map { value -> WorkoutSession in
            var copy = value
            copy.id = sessionIDs[value.id]!
            copy.weekID = weekIDs[value.weekID] ?? value.weekID
            return copy
        }
        let prescriptions = payload.prescriptions.map { value -> WorkoutExercisePrescription in
            var copy = value
            copy.id = makeUUID()
            copy.sessionID = sessionIDs[value.sessionID] ?? value.sessionID
            return copy
        }
        var progression = payload.progression
        progression?.planID = documentID
        return WorkoutPlanSyncPayload(
            plan: plan,
            phases: phases,
            weeks: weeks,
            sessions: sessions,
            prescriptions: prescriptions,
            progression: progression
        )
    }
}

struct CompletedWorkoutSnapshot: Identifiable, Codable, Hashable {
    var id: UUID
    var ownerID: UUID
    var payload: Data
    var completedAt: Date
    var uploadedAt: Date? = nil
    var isSeededDemoData: Bool = false
}

enum WorkoutShareAudience: String, Codable, CaseIterable, Identifiable {
    case `private`, `public`, friends, gym

    var id: String { rawValue }

    var label: String {
        switch self {
        case .private: "Private"
        case .public: "Public"
        case .friends: "Friends"
        case .gym: "Gym members"
        }
    }
}

struct WorkoutShareBaseline: Equatable {
    struct Record: Equatable {
        let id: UUID
        let audience: WorkoutShareAudience
        let title: String
        let detail: String
        // Retain the server's timestamp precision for the next compare-and-set.
        let removedAt: String?
    }

    let ownerID: UUID
    let workoutID: UUID
    let record: Record?

    var audience: WorkoutShareAudience {
        guard let record, record.removedAt == nil else { return .private }
        return record.audience
    }
}

enum WorkoutSharingError: LocalizedError, Equatable {
    case conflict
    case confirmationUnavailable
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .conflict: "Workout sharing changed on another device. Reload to review the saved choice."
        case .confirmationUnavailable: "Workout sharing could not be confirmed. Reload before editing again."
        case .invalidResponse: "Workout sharing could not be read. Reload before editing."
        }
    }
}

struct SharedWorkoutCursor: Equatable {
    let ownerID: UUID
    let viewerID: UUID
    let publicPreview: Bool
    let completedAt: String
    let workoutID: UUID
}

struct SharedWorkoutPage: Equatable {
    let workouts: [SharedWorkout]
    let nextCursor: SharedWorkoutCursor?
}

struct SharedWorkout: Identifiable, Equatable {
    struct Exercise: Decodable, Identifiable, Equatable {
        let id: UUID
        let exerciseID: String
        let exerciseName: String
        let bodyPart: String?
        let equipment: String?
        let trackingType: String?
        let order: Int?
        let machineLoadType: MachineLoadType?
    }

    struct SetRecord: Decodable, Identifiable, Equatable {
        let id: UUID
        let prescriptionID: UUID
        let setNumber: Int
        let weight: Double?
        let reps: Int
        let rpe: Double?
        let isWarmup: Bool
        let recordedUnit: UnitSystem

        private enum CodingKeys: String, CodingKey {
            case id, prescriptionID, setNumber, weight, reps, rpe, isWarmup, recordedUnit, isComplete
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            guard try fields.decode(Bool.self, forKey: .isComplete) else { throw WorkoutSharingError.invalidResponse }
            id = try fields.decode(UUID.self, forKey: .id)
            prescriptionID = try fields.decode(UUID.self, forKey: .prescriptionID)
            setNumber = try fields.decode(Int.self, forKey: .setNumber)
            weight = try fields.decode(Double?.self, forKey: .weight)
            reps = try fields.decode(Int.self, forKey: .reps)
            rpe = try fields.decode(Double?.self, forKey: .rpe)
            isWarmup = try fields.decode(Bool.self, forKey: .isWarmup)
            recordedUnit = try fields.decode(UnitSystem.self, forKey: .recordedUnit)
        }
    }

    let id: UUID
    let ownerID: UUID
    let shareID: UUID
    let title: String
    let detail: String
    let audience: WorkoutShareAudience
    let completedAt: Date
    let duration: TimeInterval
    let unit: UnitSystem
    let exercises: [Exercise]
    let sets: [SetRecord]
}

struct CompletedLiftCursor: Equatable {
    let ownerID: UUID
    let viewerID: UUID
    let publicPreview: Bool
    let completedAt: String
    let workoutID: UUID
    let setID: UUID
}

struct CompletedLiftPage: Equatable {
    let ownerID: UUID
    let canEditPrivacy: Bool
    let records: [CompletedLiftRecord]
    let publicByDefault: Bool
    let nextCursor: CompletedLiftCursor?
}

struct CompletedLiftRecord: Identifiable, Equatable {
    let ownerID: UUID
    let workoutID: UUID
    let setID: UUID
    let completedAt: Date
    let exerciseName: String
    let trackingType: String
    let setNumber: Int
    let weightKilograms: Double?
    let reps: Int?
    let seconds: Int?
    let isWarmup: Bool
    let isPrivate: Bool
    let canEditPrivacy: Bool
    let pageBefore: CompletedLiftCursor?

    var id: String { "\(workoutID.uuidString):\(setID.uuidString)" }
}

struct PublicWorkoutSummary: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var completedAt: Date
    var duration: Double
    var setCount: Int
    var exerciseNames: [String]

    init(workout: CompletedWorkout) {
        id = workout.id
        name = workout.name
        completedAt = workout.completedAt
        duration = workout.duration
        setCount = workout.completedWorkingSets.count
        exerciseNames = workout.exercisesWithCompletedWorkingSets.map(\.exerciseName)
    }

    init(id: UUID, name: String, completedAt: Date, duration: Double, setCount: Int, exerciseNames: [String]) {
        self.id = id
        self.name = name
        self.completedAt = completedAt
        self.duration = duration
        self.setCount = setCount
        self.exerciseNames = exerciseNames
    }
}

enum WorkoutPRSubmissionState: String, Codable, Hashable {
    case pending
    case uploading
    case failed
    case submitted
}

struct WorkoutPRCandidate: Identifiable, Codable, Hashable {
    var id: UUID { setID }
    var completedWorkoutID: UUID
    var setID: UUID
    var exerciseSnapshotID: UUID
    var rankingExerciseID: String
    var exerciseName: String
    var weight: Double
    var repetitions: Int
    var unit: UnitSystem
    var previousBestKilograms: Double?

    var normalizedKilograms: Double {
        unit == .kilograms ? weight : RankingCalculator.poundsToKilograms(weight)
    }
}

struct PendingWorkoutPRSubmission: Identifiable, Codable, Hashable {
    var canRetry: Bool { state == .pending || state == .failed }

    var id: UUID
    var candidate: WorkoutPRCandidate
    var localVideoURL: URL?
    var state: WorkoutPRSubmissionState
    var attemptCount: Int
    var lastError: String?
    var submissionID: UUID?
    var updatedAt: Date
    var reservedSubmissionID: UUID? = nil
}

struct WorkoutPreferences: Codable, Hashable {
    var automaticallySubmitVideoBackedPRs = false
    var didExplainAutomaticPRs = false
    var defaultRestTimerEnabled = true
    var adaptiveRestTimerEnabled: Bool? = nil
    var workoutDayRemindersEnabled: Bool? = nil
    var missedWorkoutRemindersEnabled: Bool? = nil
}

struct WorkoutPersistenceSnapshot: Codable, Hashable {
    static let seedCleanupVersion = 10
    static let currentVersion = 12

    var schemaVersion: Int
    var currentProfile: UserProfile? = nil
    var profiles: [UserProfile]? = nil
    var gyms: [Gym]? = nil
    var gymRequests: [GymRequest]? = nil
    var joinedGymIDs: Set<UUID>? = nil
    var plans: [WorkoutPlan]
    var phases: [WorkoutPhase]
    var weeks: [WorkoutWeek]
    var sessions: [WorkoutSession]
    var prescriptions: [WorkoutExercisePrescription]
    var setLogs: [WorkoutSetLog]
    var feedback: [WorkoutFeedback]
    var customExercises: [TrainingExerciseCatalogItem]
    var legacyEntries: [WorkoutExerciseEntry]
    var bodyweightEntries: [BodyweightEntry]
    var strainEntries: [StrainEntry]? = nil
    var injuryEntries: [InjuryEntry]? = nil
    var activeWorkout: ActiveWorkoutState?
    var completedWorkouts: [CompletedWorkout]
    var pendingPRSubmissions: [PendingWorkoutPRSubmission]
    var preferences: WorkoutPreferences
    var planProgressionSettings: [WorkoutPlanProgressionSettings]? = nil
    var achievementUnlocks: [AchievementUnlock]? = nil
    var rankingHistory: [RankingHistorySnapshot]? = nil
    var pendingCompletedWorkoutUploads: [CompletedWorkoutSnapshot]? = nil
    var deletedCompletedWorkoutIDs: Set<UUID>? = nil
    var syncedCompletedWorkoutIDs: Set<UUID>? = nil
    var syncedBodyweightEntryIDs: Set<UUID>? = nil
    var workoutPlanSyncRevisions: [UUID: Int]? = nil
    var workoutPlanLastSyncedPayloads: [UUID: Data]? = nil
    var pendingRemoteWorkoutPlanDeletions: Set<UUID>? = nil
    var pendingFriendActivityShares: [PendingFriendActivityShare]? = nil
}
