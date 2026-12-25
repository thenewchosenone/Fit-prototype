import Foundation

enum WorkoutProgramCatalog {
    private static let originalTemplates: [WorkoutProgramTemplate] = [
        fullBodyFoundation,
        threeMonthFoundationShape,
        bodybuildingUpperLower,
        bodybuildingTransformationIntermediateAdvanced,
        bodybuildingPushPullLegs,
        beginnerPowerlifting,
        intermediatePowerlifting,
        advancedPowerlifting,
        cablesOnlyFoundation,
        freeWeightsOnlyFoundation,
        adaptiveTemplate(strength: true, days: 3),
        adaptiveTemplate(strength: false, days: 3),
        beginnerLinearStrength,
        dumbbellsOnly,
        thirtyMinuteFullBody,
        bodybuildingBroSplit,
        threeDayPushPullLegs,
        powerbuildingUpperLower,
        machinesOnly,
        bodyweightHome
    ]

    private static let originalVariants = originalTemplates.flatMap { template in
        guard template.id.hasPrefix("adaptive_") else { return [template] }
        return (2...6).map { adaptiveTemplate(strength: template.id.hasPrefix("adaptive_strength_"), days: $0) }
    }
    private static let currentByID = Dictionary(uniqueKeysWithValues: originalVariants.map { ($0.id, updatedTemplate($0)) })

    static let templates = originalTemplates.compactMap { template(id: $0.id) }

    static func template(id: String, version: Int? = nil) -> WorkoutProgramTemplate? {
        if let current = currentByID[id],
           version == current.version || (version == nil && MockData.updatedTrainingWritesEnabled) {
            return current
        }
        return originalVariants.first { $0.id == id && (version == nil || $0.version == version) }
    }

    static func scheduleVariants(for template: WorkoutProgramTemplate) -> [WorkoutProgramTemplate] {
        guard template.id.hasPrefix("adaptive_strength_") || template.id.hasPrefix("adaptive_hypertrophy_") else { return [template] }
        let prefix = template.id.hasPrefix("adaptive_strength_") ? "adaptive_strength_" : "adaptive_hypertrophy_"
        return (2...6).compactMap { self.template(id: "\(prefix)\($0)d_12") }
    }

    static let selectableExerciseIDs = Set(MockData.selectableTrainingExercises.map(\.id))
    private static let bundledExerciseIDs = Set(MockData.trainingExerciseLibrary.map(\.id))

    static func canEnroll(_ candidate: WorkoutProgramTemplate) -> Bool {
        guard candidate == template(id: candidate.id) else { return false }
        let usesLegacyCatalog = !MockData.updatedTrainingWritesEnabled
        let weeks = usesLegacyCatalog ? Array(1...12) : [1, 6]
        return candidate.sessions.enumerated().allSatisfy { sessionIndex, session in
            session.exercises.enumerated().allSatisfy { exerciseIndex, base in
                weeks.allSatisfy { week in
                    let exercise = effectiveTemplateExercise(
                        base, templateID: candidate.id, templateVersion: candidate.version,
                        sessionIndex: sessionIndex, exerciseIndex: exerciseIndex, week: week
                    )
                    if usesLegacyCatalog {
                        return isLegacyPrescriptionExercise(exercise.exerciseID) &&
                            exercise.substitutionExerciseIDs.allSatisfy(isLegacyPrescriptionExercise)
                    }
                    return selectableExerciseIDs.contains(exercise.exerciseID) && MockData.canSelectExercise(exercise.exerciseID)
                }
            }
        }
    }

    static func isLegacyPrescriptionExercise(_ id: String) -> Bool {
        bundledExerciseIDs.contains(id) && MockData.isOriginalExercise(id)
    }

    static func usesLegacySubstitutions(
        _ exercise: WorkoutProgramExerciseTemplate, templateID: String, templateVersion: Int,
        sessionIndex: Int, exerciseIndex: Int
    ) -> Bool {
        guard !MockData.updatedTrainingWritesEnabled, templateVersion == 1,
              let original = template(id: templateID, version: 1),
              original.sessions.indices.contains(sessionIndex) else { return false }
        let exercises = original.sessions[sessionIndex].exercises
        return exercises.indices.contains(exerciseIndex) && exercises[exerciseIndex] == exercise
    }

    private static let transformationID = "bodybuilding_transformation_intermediate_advanced_12"
    private static let updatedMovementIDs = [
        "cable_kickback": "cable_glute_kickback",
        "cable_crossover": "cable_fly",
        "cable_wide_grip_pulldown": "lat_pulldown",
        "cable_bayesian_curl": "incline_db_curl",
        "machine_smith_lunge": "machine_smith_reverse_lunge",
        "machine_neutral_grip_pulldown": "repdb_v_bar_lat_pulldown",
        "machine_front_lat_pulldown": "repdb_v_bar_lat_pulldown",
        "machine_t_bar_row": "barbell_t_bar_row",
        "cable_single_arm_fly": "cable_fly",
        "cable_cross_body_triceps_extension": "cable_triceps_pressdown_single",
        "cable_straight_bar_pushdown": "triceps_pressdown",
        "cable_pullover": "cable_straight_arm_pulldown",
        "cable_squat": "bodyweight_squat",
        "cable_lunge": "bodyweight_reverse_lunge",
        "cable_romanian_deadlift": "cable_pull_through",
        "farmers_carry": "db_farmer_carry",
        "dumbbell_glute_bridge": "dumbbell_hip_thrust",
        "machine_incline_chest_press": "machine_smith_incline_press",
        "machine_plate_loaded_pec_fly": "machine_vertical_chest_fly",
        "cable_low_to_high_fly": "pec_deck",
        "cable_low_row": "repdb_one_arm_seated_cable_row",
        "cable_shoulder_press": "repdb_seated_smith_machine_shoulder_press",
        "dumbbell_walking_lunge": "dumbbell_reverse_lunge"
    ]
    private static let retiredSubstitutions: Set<String> = [
        "band_hip_abduction", "cable_hip_abduction", "cable_hip_adduction", "machine_nordic_curl", "machine_sissy_squat"
    ]

    private static func updatedTemplate(_ source: WorkoutProgramTemplate) -> WorkoutProgramTemplate {
        let usesChangedMovement = source.sessions.flatMap(\.exercises).contains { item in
            updatedMovementIDs[item.exerciseID] != nil || item.substitutionExerciseIDs.contains { updatedMovementIDs[$0] != nil }
        }
        guard usesChangedMovement || source.id == transformationID else { return source }
        var template = source
        template.version = 2
        if template.id == "cables_only_foundation_12" {
            template.name = "Cables + Bodyweight"
            template.summary = "Four days of cable training with bodyweight squats and reverse lunges. No free weights required."
        }
        if template.id == transformationID {
            template.summary = "Five weekly sessions with upper, lower, pull, push and leg days. Exercise variations change in week 6."
        }
        for index in template.sessions.indices {
            template.sessions[index].exercises = source.sessions[index].exercises.map { item in
                var updated = item
                if template.id == "dumbbells_only_12", item.exerciseID == "dumbbell_glute_bridge" {
                    updated.exerciseID = "dumbbell_deadlift"
                } else {
                    updated.exerciseID = updatedMovementIDs[item.exerciseID] ?? item.exerciseID
                }
                var seen = Set([updated.exerciseID])
                updated.substitutionExerciseIDs = item.exerciseID == "machine_hip_adductor" ? [] : item.substitutionExerciseIDs
                    .filter { !retiredSubstitutions.contains($0) }
                    .map { updatedMovementIDs[$0] ?? $0 }
                    .filter { seen.insert($0).inserted }
                return updated
            }
        }
        return template
    }

    private static func adaptiveTemplate(strength: Bool, days: Int) -> WorkoutProgramTemplate {
        var sessions: [WorkoutProgramSessionTemplate]
        switch days {
        case 2: sessions = Array(fullBodyFoundation.sessions.prefix(2))
        case 3: sessions = fullBodyFoundation.sessions
        case 4: sessions = bodybuildingUpperLower.sessions
        case 5: sessions = bodybuildingTransformationIntermediateAdvanced.sessions
        default: sessions = bodybuildingPushPullLegs.sessions
        }
        let primaryLifts: Set<String> = ["back_squat", "barbell_bench_press", "conventional_deadlift", "barbell_overhead_press", "romanian_deadlift", "incline_db_press", "leg_press", "hack_squat", "hip_thrust", "machine_chest_press", "machine_shoulder_press"]
        for index in sessions.indices {
            sessions[index].exercises = sessions[index].exercises.map { base in
                var exercise = base
                exercise.sets = min(base.sets, days >= 5 ? 2 : 3)
                if primaryLifts.contains(base.exerciseID) {
                    exercise.reps = strength ? "4-6" : "8-12"
                    exercise.restSeconds = strength ? 180 : 120
                }
                return exercise
            }
        }
        return WorkoutProgramTemplate(
            id: "adaptive_\(strength ? "strength" : "hypertrophy")_\(days)d_12", version: 1,
            name: strength ? "Adaptive Strength" : "Adaptive Hypertrophy",
            summary: "Choose 2–6 training days before starting. \(strength ? "Practice heavier compound lifts with supporting accessories." : "Build muscle with compound lifts and focused accessory work.") Logged reps and effort guide your next working weights. Requires a full gym; choose initial loads manually.",
            category: strength ? .general : .bodybuilding, level: .intermediate,
            daysPerWeek: days, defaultProgression: .adaptive, sessions: sessions, requiredTrainingMaxExerciseIDs: []
        )
    }

    static func weekTitle(_ week: Int) -> String {
        switch week {
        case 4, 8: "Week \(week) · Deload"
        case 12: "Week 12 · Recovery & Performance Check"
        default: "Week \(week)"
        }
    }

    static func rirTarget(for week: Int) -> Int {
        switch week {
        case 1, 5: 3
        case 2, 6, 9: 2
        case 3, 7, 10, 11: 1
        case 4, 8, 12: 4
        default: 2
        }
    }

    static func volumeMultiplier(for week: Int) -> Double {
        switch week {
        case 4, 8, 12: 0.55
        case 9...11: 0.85
        default: 1
        }
    }

    static func percentage(for week: Int) -> Double {
        [0.65, 0.675, 0.70, 0.60, 0.725, 0.75, 0.775, 0.625, 0.80, 0.85, 0.90, 0.60][max(0, min(11, week - 1))]
    }

    static func percentage(for week: Int, exerciseID: String) -> Double {
        switch exerciseID {
        case "back_squat":
            return [0.65, 0.675, 0.70, 0.60, 0.725, 0.75, 0.775, 0.625, 0.80, 0.85, 0.875, 0.60][max(0, min(11, week - 1))]
        case "barbell_bench_press":
            return [0.675, 0.70, 0.725, 0.625, 0.75, 0.775, 0.80, 0.65, 0.825, 0.875, 0.90, 0.625][max(0, min(11, week - 1))]
        case "conventional_deadlift":
            return [0.625, 0.65, 0.675, 0.575, 0.70, 0.725, 0.75, 0.60, 0.775, 0.825, 0.85, 0.575][max(0, min(11, week - 1))]
        default:
            return percentage(for: week)
        }
    }

    static func percentage(for week: Int, exerciseID: String, templateID: String, sessionIndex: Int) -> Double {
        if templateID == "intermediate_powerlifting_12" {
            let techniqueDay = (exerciseID == "barbell_bench_press" && sessionIndex == 1) ||
                (exerciseID == "conventional_deadlift" && sessionIndex == 3)
            let volumeDay = (exerciseID == "back_squat" && sessionIndex == 2) ||
                (exerciseID == "barbell_bench_press" && sessionIndex == 0)
            let base = percentage(for: week, exerciseID: exerciseID)
            return max(0.50, base - (techniqueDay ? 0.15 : volumeDay ? 0.10 : 0))
        }
        guard templateID == "advanced_powerlifting_peak_12" else {
            return percentage(for: week, exerciseID: exerciseID)
        }

        let index = max(0, min(11, week - 1))
        let base: Double
        let sessionOffset: Double
        switch exerciseID {
        case "back_squat":
            base = [0.775, 0.80, 0.825, 0.65, 0.825, 0.85, 0.875, 0.675, 0.90, 0.95, 1.0, 0.65][index]
            sessionOffset = sessionIndex == 0 ? 0.10 : 0
        case "barbell_bench_press":
            base = [0.80, 0.825, 0.85, 0.675, 0.85, 0.875, 0.90, 0.70, 0.925, 0.975, 1.0, 0.675][index]
            sessionOffset = sessionIndex == 0 ? 0.10 : sessionIndex == 3 ? 0.15 : 0
        case "conventional_deadlift":
            base = [0.75, 0.775, 0.80, 0.625, 0.80, 0.825, 0.85, 0.65, 0.875, 0.925, 0.975, 0.625][index]
            sessionOffset = sessionIndex == 1 ? 0.15 : 0
        default:
            return percentage(for: week, exerciseID: exerciseID)
        }
        return max(0.50, base - sessionOffset)
    }

    static func phaseSummary(for template: WorkoutProgramTemplate) -> [String] {
        switch template.id {
        case "beginner_linear_strength_12":
            return [
                "Weeks 1–3 · Learn the lifts and add weight after successful workouts",
                "Week 4 · Lighter recovery week",
                "Weeks 5–7 · Continue linear progression; reset after three stalls",
                "Week 8 · Lighter recovery week",
                "Weeks 9–11 · Continue building with the same sets and reps",
                "Week 12 · Recovery and review"
            ]
        case "three_month_foundation_shape_12":
            return [
                "Weeks 1–4 · Month 1 foundation",
                "Weeks 5–8 · Month 2 strength and shape",
                "Weeks 9–12 · Month 3 progressive overload"
            ]
        case "bodybuilding_transformation_intermediate_advanced_12":
            return [
                "Week 1 · Intro and technique",
                "Weeks 2–5 · Foundation volume",
                "Week 6 · Exercise-rotation ramp",
                "Weeks 7–11 · Progression and higher effort",
                "Week 12 · Deload and recovery"
            ]
        case "intermediate_powerlifting_12":
            return [
                "Weeks 1–3 · Base volume",
                "Week 4 · Deload",
                "Weeks 5–7 · Intensification",
                "Week 8 · Deload",
                "Weeks 9–11 · Peak practice",
                "Week 12 · Recovery and performance check"
            ]
        case "advanced_powerlifting_peak_12":
            return [
                "Weeks 1–3 · Competition-lift base",
                "Week 4 · Deload",
                "Weeks 5–7 · Strength intensification",
                "Week 8 · Deload",
                "Weeks 9–11 · Heavy practice",
                "Week 12 · Recovery"
            ]
        default:
            return [
                "Weeks 1–3 · Foundation",
                "Week 4 · Deload",
                "Weeks 5–7 · Progressive overload",
                "Week 8 · Deload",
                "Weeks 9–11 · Intensification",
                "Week 12 · Recovery and performance check"
            ]
        }
    }

    static func effectiveTemplateExercise(
        _ template: WorkoutProgramExerciseTemplate,
        templateID: String,
        templateVersion: Int,
        sessionIndex: Int,
        exerciseIndex: Int,
        week: Int
    ) -> WorkoutProgramExerciseTemplate {
        if templateID == "advanced_powerlifting_peak_12" {
            var adjusted = template
            let isPrimaryIntensityLift =
                (sessionIndex == 2 && template.exerciseID == "back_squat") ||
                (sessionIndex == 1 && template.exerciseID == "barbell_bench_press") ||
                (sessionIndex == 3 && template.exerciseID == "conventional_deadlift")
            if isPrimaryIntensityLift {
                adjusted.sets = week == 11 ? 2 : week >= 9 && week <= 10 ? 3 : 4
                adjusted.reps = switch week {
                case 1...3: "4-5"
                case 4: "3"
                case 5...7: "3-4"
                case 8: "2-3"
                case 9...10: "2"
                case 11: "1"
                default: "3"
                }
            }
            return adjusted
        }
        var adjusted = template
        if templateID == "three_month_foundation_shape_12" {
            let month = min(2, max(0, (week - 1) / 4))
            if let prescription = threeMonthPrescription(sessionIndex: sessionIndex, exerciseIndex: exerciseIndex, month: month) {
                adjusted.sets = prescription.sets
                adjusted.reps = prescription.reps
            }
            if templateVersion == 2 && week >= 5 {
                adjusted.reps = switch template.exerciseID {
                case "bodyweight_bird_dog": week < 9 ? "8/side" : "10/side"
                case "machine_hip_abductor": "15-20"
                case "cable_glute_kickback": "12-15/leg"
                case "cable_pallof_press": week < 9 ? "10/side" : "10-15/side"
                case "machine_abdominal_crunch": "10-15"
                case "bodyweight_dead_bug": week < 9 ? "6-8/side" : "8/side"
                default: adjusted.reps
                }
            }
        }

        if templateID == transformationID, week >= 6, let rotation = rotationID(
            version: templateVersion, sessionIndex: sessionIndex, exerciseIndex: exerciseIndex
        ) {
            adjusted.exerciseID = rotation
            if templateVersion == 2, rotation != template.exerciseID {
                adjusted.substitutionExerciseIDs = [template.exerciseID == "pull_up" ? "repdb_v_bar_lat_pulldown" : template.exerciseID]
            }
        }
        if templateVersion == 2, !adjusted.reps.contains("/") {
            switch adjusted.exerciseID {
            case "machine_smith_reverse_lunge", "bodyweight_reverse_lunge", "dumbbell_reverse_lunge", "bulgarian_split_squat", "cable_glute_kickback":
                adjusted.reps += "/leg"
            case "dumbbell_concentration_curl", "cable_triceps_pressdown_single", "single_arm_db_row", "cable_lateral_raise":
                adjusted.reps += "/arm"
            case "bodyweight_dead_bug":
                adjusted.reps += "/side"
            default:
                break
            }
        }
        return adjusted
    }

    private static let legacyRotations = [
        ["incline_db_press", "pec_deck", "cable_wide_grip_pulldown", "cable_lateral_raise", "machine_smith_row", "overhead_triceps_extension", "cable_bayesian_curl"],
        ["lying_leg_curl", "machine_smith_lunge", "machine_back_extension", "leg_extension", "machine_smith_calf_raise", "machine_abdominal_crunch"],
        ["cable_wide_grip_pulldown", "machine_t_bar_row", "cable_rear_delt_fly", "machine_smith_shrug", "cable_rope_hammer_curl", "dumbbell_concentration_curl"],
        ["machine_chest_press", "db_shoulder_press", "cable_single_arm_fly", "cable_lateral_raise", "dumbbell_skull_crusher", "cable_straight_bar_pushdown", "bodyweight_dead_bug"],
        ["hack_squat", "seated_leg_curl", "bulgarian_split_squat", "leg_extension", "machine_hip_adductor", "machine_hip_abductor", "machine_standing_calf_raise"]
    ]
    private static let updatedPullRotation = [
        "lat_pulldown", "barbell_t_bar_row", "seated_cable_row", "cable_rear_delt_fly",
        "machine_smith_shrug", "cable_rope_hammer_curl", "dumbbell_concentration_curl"
    ]

    private static func rotationID(version: Int, sessionIndex: Int, exerciseIndex: Int) -> String? {
        guard legacyRotations.indices.contains(sessionIndex) else { return nil }
        let rotations = version == 2 && sessionIndex == 2 ? updatedPullRotation : legacyRotations[sessionIndex]
        guard rotations.indices.contains(exerciseIndex) else { return nil }
        let id = rotations[exerciseIndex]
        guard version == 2 else { return id }
        return id == "cable_bayesian_curl" ? "cable_biceps_curl" : updatedMovementIDs[id] ?? id
    }

    static func workingSetCount(
        for templateID: String,
        templateVersion: Int = 1,
        baseSets: Int,
        sessionIndex: Int,
        exerciseIndex: Int,
        week: Int
    ) -> Int {
        if templateID == "three_month_foundation_shape_12" { return baseSets }
        if templateID == "beginner_linear_strength_12", ![4, 8, 12].contains(week) { return baseSets }
        guard templateID == transformationID else {
            if (9...11).contains(week) {
                return max(1, Int((Double(baseSets) * volumeMultiplier(for: week)).rounded(.down)))
            }
            return max(1, Int((Double(baseSets) * volumeMultiplier(for: week)).rounded()))
        }
        if week <= 2 || week == 6 { return 1 }
        if week <= 5 { return max(1, Int((Double(baseSets) * volumeMultiplier(for: week)).rounded())) }

        let progressionSets = [
            [3, 2, 3, 2, 2, 2, 2],
            [2, 3, 3, 2, 2, 2],
            templateVersion == 2 ? [2, 3, 2, 2, 2, 3, 2] : [2, 3, 2, 2, 3, 2],
            [3, 2, 2, 2, 3, 2, 2],
            templateVersion == 2 ? [3, 2, 2, 2, 2, 2, 3] : [3, 2, 2, 2, 2, 3]
        ]
        guard progressionSets.indices.contains(sessionIndex), progressionSets[sessionIndex].indices.contains(exerciseIndex) else {
            return max(1, Int((Double(baseSets) * volumeMultiplier(for: week)).rounded()))
        }
        return max(1, Int((Double(progressionSets[sessionIndex][exerciseIndex]) * volumeMultiplier(for: week)).rounded()))
    }

    private static func exercise(_ id: String, _ sets: Int, _ reps: String, _ rest: Int = 120, _ notes: String = "") -> WorkoutProgramExerciseTemplate {
        WorkoutProgramExerciseTemplate(exerciseID: id, sets: sets, reps: reps, restSeconds: rest, notes: notes)
    }

    private static func threeMonthPrescription(sessionIndex: Int, exerciseIndex: Int, month: Int) -> (sets: Int, reps: String)? {
        let prescriptions: [[[(Int, String)]]] = [
            [
                [(3, "10-12"), (3, "10-12"), (3, "10-12"), (2, "15-20"), (2, "6-8/side"), (2, "12-15")],
                [(3, "10-12"), (3, "10-12"), (2, "10-12"), (2, "12-15"), (2, "10-15"), (2, "10-15"), (2, "6-8/side")],
                [(3, "10-12"), (3, "10-12"), (3, "10-15"), (2, "15-20"), (2, "12/leg"), (2, "8-10/side"), (2, "12-15")]
            ],
            [
                [(3, "10-12"), (2, "10-12"), (3, "10-15"), (2, "15-20"), (2, "6-8/side"), (2, "12-15")],
                [(3, "8-12"), (3, "8-12"), (3, "10-12"), (3, "12-15"), (3, "10-15"), (3, "10-15"), (2, "15-30 sec/side"), (2, "8/side")],
                [(3, "10-12"), (3, "10-12"), (2, "10-12"), (2, "12-15/leg"), (2, "15-20"), (2, "10/side"), (2, "10-15")]
            ],
            [
                [(4, "8-12"), (2, "10-12"), (3, "10-15"), (3, "10-12"), (2, "15-20"), (2, "8/side"), (2, "10-15")],
                [(3, "8-12"), (3, "8-12"), (3, "10-12"), (3, "12-15"), (3, "10-15"), (3, "10-15"), (2, "10/side"), (2, "20-30 sec/side")],
                [(3, "8-12"), (4, "8-12"), (3, "10-12"), (2, "12-15/leg"), (2, "15-20"), (3, "10-15"), (2, "8/side")]
            ]
        ]
        guard prescriptions.indices.contains(month), prescriptions[month].indices.contains(sessionIndex), prescriptions[month][sessionIndex].indices.contains(exerciseIndex) else { return nil }
        return prescriptions[month][sessionIndex][exerciseIndex]
    }

    private static func exercise(_ id: String, _ sets: Int, _ reps: String, _ rest: Int, _ substitutions: [String], _ notes: String = "") -> WorkoutProgramExerciseTemplate {
        WorkoutProgramExerciseTemplate(exerciseID: id, sets: sets, reps: reps, restSeconds: rest, notes: notes, substitutionExerciseIDs: substitutions)
    }

    private static let fullBodyFoundation = WorkoutProgramTemplate(
        id: "full_body_foundation_12",
        version: 1,
        name: "Full Body Foundation",
        summary: "A beginner-friendly three-day program for learning the major movement patterns and building balanced strength.",
        category: .general,
        level: .beginner,
        daysPerWeek: 3,
        defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Full Body A", exercises: [
                exercise("back_squat", 3, "6-8", 180), exercise("barbell_bench_press", 3, "6-8", 180),
                exercise("seated_cable_row", 3, "8-12"), exercise("romanian_deadlift", 2, "8-10", 150), exercise("plank", 3, "30-60 sec", 60)
            ]),
            .init(dayIndex: 4, name: "Full Body B", exercises: [
                exercise("conventional_deadlift", 2, "4-6", 210), exercise("barbell_overhead_press", 3, "6-8", 150),
                exercise("lat_pulldown", 3, "8-12"), exercise("bulgarian_split_squat", 2, "8-10"), exercise("ez_bar_curl", 2, "10-12", 75)
            ]),
            .init(dayIndex: 6, name: "Full Body C", exercises: [
                exercise("leg_press", 3, "8-12", 150), exercise("incline_db_press", 3, "8-12", 120),
                exercise("chest_supported_row", 3, "8-12"), exercise("hip_thrust", 2, "8-12", 150), exercise("triceps_pressdown", 2, "10-15", 75)
            ])
        ],
        requiredTrainingMaxExerciseIDs: []
    )

    private static let beginnerLinearStrength = WorkoutProgramTemplate(
        id: "beginner_linear_strength_12", version: 1, name: "Beginner Linear Strength",
        summary: "Three full-body barbell workouts each week. Add weight after completing every prescribed rep, repeat the load after a miss, and reset after three completed attempts stall at the same weight. Requires a barbell, plates, rack, and bench. Choose conservative initial loads; weeks 4, 8, and 12 are lighter recovery weeks.",
        category: .general, level: .beginner, daysPerWeek: 3, defaultProgression: .linear,
        sessions: [
            .init(dayIndex: 2, name: "Squat + Bench A", exercises: [
                exercise("back_squat", 3, "5", 180), exercise("barbell_bench_press", 3, "5", 180),
                exercise("barbell_row", 3, "5", 120)
            ]),
            .init(dayIndex: 4, name: "Squat + Press B", exercises: [
                exercise("back_squat", 3, "5", 180), exercise("barbell_overhead_press", 3, "5", 180),
                exercise("conventional_deadlift", 1, "5", 240)
            ]),
            .init(dayIndex: 6, name: "Squat + Bench C", exercises: [
                exercise("back_squat", 3, "5", 180), exercise("barbell_bench_press", 3, "5", 180),
                exercise("barbell_row", 3, "5", 120)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let dumbbellsOnly = WorkoutProgramTemplate(
        id: "dumbbells_only_12", version: 1, name: "Dumbbells Only",
        summary: "Three full-body workouts using a pair of dumbbells and floor space. No bench, barbell, cable station, or machines required. Choose weights that leave the prescribed reps in reserve; add reps within each range before increasing the dumbbells.",
        category: .freeWeightsOnly, level: .beginner, daysPerWeek: 3, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Dumbbell Full Body A", exercises: [
                exercise("dumbbell_goblet_squat", 3, "8-12", 90), exercise("dumbbell_floor_press", 3, "8-12", 90),
                exercise("dumbbell_bent_over_row", 3, "8-12", 90), exercise("dumbbell_romanian_deadlift", 2, "8-12", 90),
                exercise("dumbbell_hammer_curl", 2, "10-15", 60)
            ]),
            .init(dayIndex: 4, name: "Dumbbell Full Body B", exercises: [
                exercise("dumbbell_reverse_lunge", 3, "8-12", 90, "Reps per leg; complete both sides before resting."),
                exercise("db_shoulder_press", 3, "8-12", 90, "Perform standing; no bench required."),
                exercise("dumbbell_bent_over_row", 3, "8-12", 90), exercise("dumbbell_glute_bridge", 3, "10-15", 90),
                exercise("dumbbell_calf_raise", 2, "12-15", 60)
            ]),
            .init(dayIndex: 6, name: "Dumbbell Full Body C", exercises: [
                exercise("dumbbell_front_squat", 3, "8-12", 90), exercise("dumbbell_floor_press", 3, "8-12", 90),
                exercise("dumbbell_romanian_deadlift", 3, "8-12", 90), exercise("dumbbell_bent_over_row", 3, "8-12", 90),
                exercise("dumbbell_rear_delt_fly", 2, "12-15", 60)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let thirtyMinuteFullBody = WorkoutProgramTemplate(
        id: "thirty_minute_full_body_12", version: 1, name: "30-Minute Full Body",
        summary: "Three gym sessions per week with four exercises and at most eight working sets per session. Allow about 30 minutes including a brief warm-up; setup and equipment wait times can extend the session. Follow the listed rests and choose weights that leave the target reps in reserve.",
        category: .general, level: .beginner, daysPerWeek: 3, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Express Full Body A", exercises: [
                exercise("leg_press", 2, "8-12", 90), exercise("machine_chest_press", 2, "8-12", 75),
                exercise("seated_cable_row", 2, "8-12", 75), exercise("dumbbell_romanian_deadlift", 2, "8-12", 90)
            ]),
            .init(dayIndex: 4, name: "Express Full Body B", exercises: [
                exercise("dumbbell_goblet_squat", 2, "8-12", 90), exercise("lat_pulldown", 2, "8-12", 75),
                exercise("dumbbell_floor_press", 2, "8-12", 75), exercise("dumbbell_glute_bridge", 2, "10-15", 75)
            ]),
            .init(dayIndex: 6, name: "Express Full Body C", exercises: [
                exercise("leg_press", 2, "8-12", 90), exercise("machine_shoulder_press", 2, "8-12", 75),
                exercise("seated_cable_row", 2, "8-12", 75), exercise("lying_leg_curl", 2, "10-15", 75)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let bodybuildingBroSplit = WorkoutProgramTemplate(
        id: "bodybuilding_bro_split_12", version: 1, name: "Bodybuilding Bro Split",
        summary: "A traditional five-day split: chest, back, legs, shoulders, and arms. Each area has one dedicated session per week. Requires a full gym and suits lifters who prefer focused body-part days.",
        category: .bodybuilding, level: .intermediate, daysPerWeek: 5, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Chest", exercises: [
                exercise("barbell_bench_press", 3, "6-10", 180), exercise("incline_db_press", 3, "8-12", 120),
                exercise("machine_chest_press", 2, "10-15", 90), exercise("cable_fly", 2, "12-15", 75)
            ]),
            .init(dayIndex: 3, name: "Back", exercises: [
                exercise("lat_pulldown", 3, "8-12", 120), exercise("chest_supported_row", 3, "8-12", 120),
                exercise("seated_cable_row", 2, "10-15", 90), exercise("cable_pullover", 2, "12-15", 75)
            ]),
            .init(dayIndex: 4, name: "Legs", exercises: [
                exercise("back_squat", 3, "6-10", 180), exercise("romanian_deadlift", 3, "8-10", 150),
                exercise("leg_extension", 2, "12-15", 75), exercise("lying_leg_curl", 2, "10-15", 90),
                exercise("machine_standing_calf_raise", 3, "12-15", 75)
            ]),
            .init(dayIndex: 6, name: "Shoulders", exercises: [
                exercise("db_shoulder_press", 3, "8-12", 120), exercise("cable_lateral_raise", 3, "12-20", 60),
                exercise("rear_delt_fly", 3, "12-20", 60), exercise("dumbbell_shrug", 2, "10-15", 90)
            ]),
            .init(dayIndex: 7, name: "Arms", exercises: [
                exercise("ez_bar_curl", 3, "8-12", 75), exercise("triceps_pressdown", 3, "10-15", 75),
                exercise("incline_db_curl", 2, "10-15", 75), exercise("overhead_triceps_extension", 2, "10-15", 75)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let threeDayPushPullLegs: WorkoutProgramTemplate = {
        var template = bodybuildingPushPullLegs
        template.id = "bodybuilding_push_pull_legs_3_day_12"
        template.name = "Bodybuilding Push / Pull / Legs · 3 Days"
        template.summary = "One push, one pull, and one leg session each week, with rest days between sessions. Each split is trained once weekly. Uses the full gym and requires fewer weekly visits than the six-day PPL plan."
        template.daysPerWeek = 3
        template.sessions = Array(template.sessions.prefix(3))
        for index in template.sessions.indices {
            template.sessions[index].dayIndex = [2, 4, 6][index]
        }
        return template
    }()

    private static let powerbuildingUpperLower = WorkoutProgramTemplate(
        id: "powerbuilding_upper_lower_12", version: 1, name: "Powerbuilding Upper / Lower",
        summary: "Four full-gym sessions combining heavy upper/lower days with higher-rep upper/lower days. Build the main lifts while keeping focused muscle-building work. Log reps and RPE for adaptive load suggestions within each session type.",
        category: .general, level: .intermediate, daysPerWeek: 4, defaultProgression: .adaptive,
        sessions: [
            .init(dayIndex: 2, name: "Upper Strength", exercises: [
                exercise("barbell_bench_press", 3, "3-5", 180), exercise("barbell_row", 3, "4-6", 150),
                exercise("barbell_overhead_press", 2, "6-8", 150), exercise("lat_pulldown", 2, "8-10", 120)
            ]),
            .init(dayIndex: 3, name: "Lower Strength", exercises: [
                exercise("back_squat", 3, "3-5", 210), exercise("romanian_deadlift", 3, "5-8", 180),
                exercise("leg_press", 2, "8-10", 120), exercise("machine_standing_calf_raise", 2, "10-15", 75),
                exercise("cable_crunch", 2, "10-15", 60)
            ]),
            .init(dayIndex: 5, name: "Upper Hypertrophy", exercises: [
                exercise("incline_db_press", 3, "8-12", 120), exercise("seated_cable_row", 3, "8-12", 120),
                exercise("lat_pulldown", 2, "10-15", 90), exercise("cable_lateral_raise", 2, "12-20", 60),
                exercise("ez_bar_curl", 2, "10-15", 75), exercise("triceps_pressdown", 2, "10-15", 75)
            ]),
            .init(dayIndex: 6, name: "Lower Hypertrophy", exercises: [
                exercise("leg_press", 3, "10-15", 120), exercise("hip_thrust", 3, "8-12", 120),
                exercise("lying_leg_curl", 3, "10-15", 90), exercise("dumbbell_reverse_lunge", 2, "10-12", 90, "Reps per leg."),
                exercise("machine_seated_calf_raise", 2, "12-15", 75)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let machinesOnly = WorkoutProgramTemplate(
        id: "machines_only_12", version: 1, name: "Machines Only",
        summary: "Three full-body sessions using guided resistance machines. No barbells, dumbbells, or cable stations required. Your gym needs chest and shoulder presses, row and pulldown machines, leg machines, and a calf machine.",
        category: .general, level: .beginner, daysPerWeek: 3, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Machine Full Body A", exercises: [
                exercise("leg_press", 3, "8-12", 120), exercise("machine_chest_press", 3, "8-12", 90),
                exercise("chest_supported_row", 3, "8-12", 90), exercise("lying_leg_curl", 2, "10-15", 90),
                exercise("machine_standing_calf_raise", 2, "12-15", 60)
            ]),
            .init(dayIndex: 4, name: "Machine Full Body B", exercises: [
                exercise("hack_squat", 3, "8-12", 120), exercise("machine_shoulder_press", 3, "8-12", 90),
                exercise("machine_front_lat_pulldown", 3, "8-12", 90), exercise("seated_leg_curl", 3, "10-15", 90),
                exercise("machine_abdominal_crunch", 2, "10-15", 60)
            ]),
            .init(dayIndex: 6, name: "Machine Full Body C", exercises: [
                exercise("leg_press", 3, "10-15", 120), exercise("machine_chest_press", 3, "10-15", 90),
                exercise("chest_supported_row", 3, "10-15", 90), exercise("seated_leg_curl", 3, "10-15", 90),
                exercise("machine_seated_calf_raise", 2, "12-15", 60)
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let bodyweightHome = WorkoutProgramTemplate(
        id: "bodyweight_home_12", version: 1, name: "Bodyweight / Home",
        summary: "Three bodyweight workouts using floor space and a pull-up bar. The bar is required for pulling work; no weights or bench are needed. Build reps before choosing harder variations, and use easier variations when you cannot reach the prescribed range.",
        category: .general, level: .beginner, daysPerWeek: 3, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Home Full Body A", exercises: [
                exercise("bodyweight_squat", 3, "10-20", 75), exercise("bodyweight_push_up", 3, "6-12", 90, "Use kneeling push-ups if needed."),
                exercise("bodyweight_negative_pull_up", 3, "3-5", 120, "Use a pull-up bar; lower under control."),
                exercise("bodyweight_glute_bridge", 3, "12-20", 60), exercise("bodyweight_dead_bug", 2, "6-10", 60, "Reps per side.")
            ]),
            .init(dayIndex: 4, name: "Home Full Body B", exercises: [
                exercise("bodyweight_reverse_lunge", 3, "8-12", 75, "Reps per leg."),
                exercise("bodyweight_pike_push_up", 2, "5-10", 90, "Shorten the range of motion if needed."),
                exercise("bodyweight_negative_pull_up", 3, "3-5", 120, "Use a pull-up bar; lower under control."),
                exercise("bodyweight_single_leg_glute_bridge", 2, "8-12", 60, "Reps per leg."),
                exercise("bodyweight_side_plank", 2, "20-40 sec", 60, "Time per side.")
            ]),
            .init(dayIndex: 6, name: "Home Full Body C", exercises: [
                exercise("bodyweight_split_squat", 3, "8-15", 75, "Reps per leg."),
                exercise("bodyweight_push_up", 3, "6-12", 90, "Use kneeling push-ups if needed."),
                exercise("bodyweight_negative_pull_up", 3, "3-5", 120, "Use a pull-up bar; lower under control."),
                exercise("bodyweight_standing_calf_raise", 3, "12-20", 60),
                exercise("bodyweight_bird_dog", 2, "6-10", 60, "Reps per side.")
            ])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let threeMonthFoundationShape = WorkoutProgramTemplate(
        id: "three_month_foundation_shape_12",
        version: 1,
        name: "Foundation, Strength & Shape",
        summary: "A 12-week, three-day program progressing from machine-based foundation work to progressive overload for glutes, legs, upper body, and core.",
        category: .general,
        level: .beginner,
        daysPerWeek: 3,
        defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Glutes + Legs + Abs", exercises: [
                exercise("hip_thrust", 3, "10-12"),
                exercise("seated_leg_curl", 3, "10-12"),
                exercise("leg_extension", 3, "10-12"),
                exercise("machine_hip_abductor", 2, "15-20"),
                exercise("bodyweight_dead_bug", 2, "6-8/side"),
                exercise("machine_abdominal_crunch", 2, "12-15")
            ]),
            .init(dayIndex: 4, name: "Back + Shoulders + Arms + Core", exercises: [
                exercise("chest_supported_row", 3, "10-12"),
                exercise("lat_pulldown", 3, "10-12"),
                exercise("machine_chest_press", 2, "10-12"),
                exercise("machine_lateral_raise", 2, "12-15"),
                exercise("triceps_pressdown", 2, "10-15"),
                exercise("dumbbell_curl", 2, "10-15"),
                exercise("bodyweight_bird_dog", 2, "6-8/side")
            ]),
            .init(dayIndex: 6, name: "Glutes + Legs + Abs", exercises: [
                exercise("hip_thrust", 3, "10-12"),
                exercise("seated_leg_curl", 3, "10-12"),
                exercise("leg_extension", 3, "10-15"),
                exercise("machine_hip_abductor", 2, "15-20"),
                exercise("cable_kickback", 2, "12/leg"),
                exercise("cable_pallof_press", 2, "8-10/side"),
                exercise("machine_abdominal_crunch", 2, "12-15")
            ])
        ],
        requiredTrainingMaxExerciseIDs: []
    )

    private static let bodybuildingUpperLower = WorkoutProgramTemplate(
        id: "bodybuilding_upper_lower_12",
        version: 1,
        name: "Bodybuilding Upper / Lower",
        summary: "Four weekly sessions balancing compound lifts with focused machine, cable, and dumbbell volume.",
        category: .bodybuilding,
        level: .intermediate,
        daysPerWeek: 4,
        defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Upper A", exercises: [exercise("barbell_bench_press", 3, "6-10", 180), exercise("lat_pulldown", 3, "8-12"), exercise("incline_db_press", 3, "8-12"), exercise("chest_supported_row", 3, "8-12"), exercise("cable_lateral_raise", 3, "12-20", 60), exercise("triceps_pressdown", 2, "10-15", 75), exercise("ez_bar_curl", 2, "10-12", 75)]),
            .init(dayIndex: 3, name: "Lower A", exercises: [exercise("back_squat", 3, "6-10", 180), exercise("romanian_deadlift", 3, "8-10", 150), exercise("leg_press", 3, "10-15", 150), exercise("lying_leg_curl", 3, "10-15", 90), exercise("machine_standing_calf_raise", 3, "10-15", 75), exercise("cable_crunch", 3, "10-15", 60)]),
            .init(dayIndex: 5, name: "Upper B", exercises: [exercise("barbell_overhead_press", 3, "6-10", 150), exercise("pull_up", 3, "6-10", 150), exercise("machine_chest_press", 3, "10-12"), exercise("seated_cable_row", 3, "10-12"), exercise("rear_delt_fly", 3, "12-20", 60), exercise("overhead_triceps_extension", 2, "10-15", 75), exercise("incline_db_curl", 2, "10-12", 75)]),
            .init(dayIndex: 6, name: "Lower B", exercises: [exercise("conventional_deadlift", 2, "5-6", 210), exercise("hack_squat", 3, "8-12", 150), exercise("hip_thrust", 3, "8-12", 150), exercise("leg_extension", 3, "12-15", 75), exercise("seated_leg_curl", 3, "10-15", 90), exercise("machine_seated_calf_raise", 3, "10-15", 75)])
        ],
        requiredTrainingMaxExerciseIDs: ["back_squat", "barbell_bench_press", "conventional_deadlift", "barbell_overhead_press"]
    )

    private static let bodybuildingTransformationIntermediateAdvanced = WorkoutProgramTemplate(
        id: "bodybuilding_transformation_intermediate_advanced_12",
        version: 1,
        name: "Bodybuilding Transformation System · Intermediate–Advanced",
        summary: "A five-day, 12-week bodybuilding split imported from the Intermediate–Advanced workbook.",
        category: .bodybuilding,
        level: .intermediateAdvanced,
        daysPerWeek: 5,
        defaultProgression: .fixed,
        sessions: [
            .init(dayIndex: 2, name: "Upper (Strength Focus)", exercises: [
                exercise("barbell_incline_bench_press", 2, "6-8", 240, ["incline_db_press", "machine_incline_chest_press"]),
                exercise("cable_crossover", 2, "8-10", 90, ["machine_plate_loaded_pec_fly", "cable_low_to_high_fly"]),
                exercise("pull_up", 2, "8-10", 150, ["machine_neutral_grip_pulldown", "lat_pulldown"]),
                exercise("cable_lateral_raise", 2, "8-10", 90, ["dumbbell_seated_lateral_raise", "machine_lateral_raise"]),
                exercise("barbell_pendlay_row", 2, "6-8", 150, ["machine_smith_row", "single_arm_db_row"]),
                exercise("overhead_triceps_extension", 2, "8-10", 90, ["cable_straight_bar_pushdown", "dumbbell_skull_crusher"]),
                exercise("cable_bayesian_curl", 2, "8-10", 90, ["incline_db_curl", "ez_bar_curl"])
            ]),
            .init(dayIndex: 3, name: "Lower (Strength Focus)", exercises: [
                exercise("lying_leg_curl", 2, "8-10", 90, ["seated_leg_curl", "bodyweight_nordic_curl"]),
                exercise("machine_smith_back_squat", 2, "6-8", 240, ["bulgarian_split_squat", "back_squat"]),
                exercise("romanian_deadlift", 2, "6-8", 150, ["dumbbell_romanian_deadlift", "machine_smith_romanian_deadlift"]),
                exercise("leg_extension", 2, "8-10", 90, ["bodyweight_reverse_nordic", "machine_sissy_squat"]),
                exercise("machine_standing_calf_raise", 2, "6-8", 90, ["machine_seated_calf_raise", "machine_smith_calf_raise"]),
                exercise("cable_crunch", 2, "8-10", 90, ["machine_abdominal_crunch", "bodyweight_crunch"])
            ]),
            .init(dayIndex: 5, name: "Pull (Hypertrophy Focus)", exercises: [
                exercise("machine_neutral_grip_pulldown", 2, "8-10", 150, ["lat_pulldown", "pull_up"]),
                exercise("chest_supported_row", 2, "8-10", 150, ["machine_t_bar_row", "dumbbell_chest_supported_row"]),
                exercise("seated_cable_row", 2, "8-10", 150, ["cable_low_row", "single_arm_db_row"]),
                exercise("cable_rear_delt_fly", 2, "10-12", 90, ["cable_face_pull", "dumbbell_rear_delt_fly"]),
                exercise("machine_shrug", 2, "10-12", 90, ["machine_smith_shrug", "dumbbell_shrug"]),
                exercise("cable_biceps_curl", 2, "10-12", 90, ["barbell_preacher_curl", "dumbbell_curl"]),
                exercise("machine_preacher_curl", 1, "12-15", 90, ["barbell_preacher_curl", "dumbbell_preacher_curl"])
            ]),
            .init(dayIndex: 6, name: "Push (Hypertrophy Focus)", exercises: [
                exercise("barbell_bench_press", 2, "8-10", 240, ["machine_chest_press", "dumbbell_bench_press"]),
                exercise("machine_shoulder_press", 2, "8-10", 150, ["cable_shoulder_press", "db_shoulder_press"]),
                exercise("dumbbell_fly", 2, "10-12", 90, ["cable_single_arm_fly", "cable_low_to_high_fly"]),
                exercise("cable_lateral_raise", 2, "10-12", 90, ["dumbbell_seated_lateral_raise", "machine_lateral_raise"]),
                exercise("overhead_triceps_extension", 2, "10-12", 90, ["cable_straight_bar_pushdown", "dumbbell_skull_crusher"]),
                exercise("cable_cross_body_triceps_extension", 1, "12-15", 90, ["dumbbell_single_arm_overhead_extension", "bodyweight_dip"]),
                exercise("hanging_leg_raise", 2, "10-20", 90, ["bodyweight_sit_up", "bodyweight_dead_bug"])
            ]),
            .init(dayIndex: 7, name: "Legs (Hypertrophy Focus)", exercises: [
                exercise("leg_press", 2, "8-10", 150, ["hack_squat", "dumbbell_walking_lunge"]),
                exercise("seated_leg_curl", 2, "10-12", 90, ["lying_leg_curl", "machine_nordic_curl"]),
                exercise("bulgarian_split_squat", 2, "8-10", 150, ["machine_smith_lunge", "dumbbell_walking_lunge"]),
                exercise("leg_extension", 2, "10-12", 90, ["bodyweight_reverse_nordic", "machine_sissy_squat"]),
                exercise("machine_hip_adductor", 2, "10-12", 90, ["cable_hip_adduction", "bodyweight_side_plank"]),
                exercise("machine_hip_abductor", 2, "10-12", 90, ["cable_hip_abduction", "band_hip_abduction"]),
                exercise("machine_standing_calf_raise", 2, "10-12", 90, ["machine_seated_calf_raise", "machine_smith_calf_raise"])
            ])
        ],
        requiredTrainingMaxExerciseIDs: []
    )

    private static let bodybuildingPushPullLegs = WorkoutProgramTemplate(
        id: "bodybuilding_ppl_12",
        version: 1,
        name: "Bodybuilding Push / Pull / Legs",
        summary: "A higher-frequency six-day split with separate A and B sessions for complete muscular development.",
        category: .bodybuilding,
        level: .intermediate,
        daysPerWeek: 6,
        defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Push A", exercises: [exercise("barbell_bench_press", 3, "6-10", 180), exercise("incline_db_press", 3, "8-12"), exercise("machine_shoulder_press", 3, "8-10"), exercise("cable_lateral_raise", 3, "12-20", 60), exercise("triceps_pressdown", 3, "10-15", 75)]),
            .init(dayIndex: 3, name: "Pull A", exercises: [exercise("machine_t_bar_row", 3, "8-12", 150), exercise("lat_pulldown", 3, "8-12"), exercise("chest_supported_row", 3, "8-12"), exercise("rear_delt_fly", 3, "12-20", 60), exercise("ez_bar_curl", 3, "8-12", 75)]),
            .init(dayIndex: 4, name: "Legs A", exercises: [exercise("back_squat", 3, "6-10", 180), exercise("romanian_deadlift", 3, "8-10", 150), exercise("leg_press", 3, "10-15", 150), exercise("lying_leg_curl", 3, "10-15", 90), exercise("machine_standing_calf_raise", 3, "10-15", 75)]),
            .init(dayIndex: 5, name: "Push B", exercises: [exercise("barbell_overhead_press", 3, "6-10", 150), exercise("machine_chest_press", 3, "8-12"), exercise("cable_fly", 3, "10-15", 75), exercise("cable_lateral_raise", 3, "12-20", 60), exercise("overhead_triceps_extension", 3, "10-15", 75)]),
            .init(dayIndex: 6, name: "Pull B", exercises: [exercise("pull_up", 3, "6-10", 150), exercise("seated_cable_row", 3, "8-12"), exercise("cable_pullover", 3, "10-15", 75), exercise("rear_delt_fly", 3, "12-20", 60), exercise("incline_db_curl", 3, "10-12", 75)]),
            .init(dayIndex: 7, name: "Legs B", exercises: [exercise("hack_squat", 3, "8-12", 150), exercise("hip_thrust", 3, "8-12", 150), exercise("bulgarian_split_squat", 3, "8-10"), exercise("leg_extension", 3, "12-15", 75), exercise("seated_leg_curl", 3, "10-15", 90), exercise("machine_seated_calf_raise", 3, "10-15", 75)])
        ],
        requiredTrainingMaxExerciseIDs: []
    )

    private static let beginnerPowerlifting = WorkoutProgramTemplate(
        id: "beginner_powerlifting_12",
        version: 1,
        name: "Beginner Powerlifting Base",
        summary: "Three focused days for learning the squat, bench press, and deadlift with repeatable novice strength prescriptions.",
        category: .powerlifting,
        level: .beginner,
        daysPerWeek: 3,
        defaultProgression: .fixed,
        sessions: [
            .init(dayIndex: 2, name: "Squat + Bench", exercises: [
                exercise("back_squat", 3, "5", 210, "Add load only when all sets are fast and technically consistent."),
                exercise("barbell_bench_press", 3, "5", 180, "Pause the first rep of each set for practice."),
                exercise("seated_cable_row", 3, "8-12", 120),
                exercise("cable_crunch", 3, "10-15", 60)
            ]),
            .init(dayIndex: 4, name: "Deadlift + Press", exercises: [
                exercise("conventional_deadlift", 1, "5", 240, "One crisp top set. Stop if positions break down."),
                exercise("barbell_overhead_press", 3, "5", 180),
                exercise("lat_pulldown", 3, "8-12", 120),
                exercise("bulgarian_split_squat", 2, "8-10", 120)
            ]),
            .init(dayIndex: 6, name: "Squat + Bench Volume", exercises: [
                exercise("back_squat", 3, "5", 210, "Use a lighter, technically perfect load."),
                exercise("barbell_bench_press", 4, "5", 180, "Controlled volume work. Leave 1-2 reps in reserve."),
                exercise("romanian_deadlift", 3, "6-8", 150),
                exercise("triceps_pressdown", 3, "10-15", 75)
            ])
        ],
        requiredTrainingMaxExerciseIDs: []
    )

    private static let intermediatePowerlifting = WorkoutProgramTemplate(
        id: "intermediate_powerlifting_12",
        version: 1,
        name: "Intermediate Powerlifting",
        summary: "A four-day base-to-peak cycle using competition lifts, controlled intensity, and tapered accessories.",
        category: .powerlifting,
        level: .intermediate,
        daysPerWeek: 4,
        defaultProgression: .percentage,
        sessions: [
            .init(dayIndex: 2, name: "Squat Intensity + Bench Volume", exercises: [
                exercise("back_squat", 4, "3-5", 240, "Competition stance. Belt/commands optional on the heaviest set."),
                exercise("barbell_bench_press", 5, "5", 210, "Paused first rep, controlled touch point."),
                exercise("chest_supported_row", 4, "8-12", 120),
                exercise("cable_crunch", 3, "10-15", 60)
            ]),
            .init(dayIndex: 4, name: "Deadlift Intensity + Bench Technique", exercises: [
                exercise("conventional_deadlift", 3, "2-4", 270, "Competition setup. Keep every rep fast from the floor."),
                exercise("barbell_bench_press", 4, "4", 180, "Pause every rep with a lighter technique load."),
                exercise("lat_pulldown", 3, "8-12", 120),
                exercise("lying_leg_curl", 3, "10-15", 90)
            ]),
            .init(dayIndex: 5, name: "Squat Volume + Posterior Chain", exercises: [
                exercise("back_squat", 4, "4-6", 210, "Backoff volume. Use a controlled load and consistent depth."),
                exercise("romanian_deadlift", 3, "6-8", 150),
                exercise("leg_press", 3, "8-12", 150),
                exercise("cable_crunch", 3, "10-15", 60)
            ]),
            .init(dayIndex: 7, name: "Bench Intensity + Deadlift Technique", exercises: [
                exercise("barbell_bench_press", 5, "1-3", 210, "Practice meet-style pauses on the heaviest sets."),
                exercise("conventional_deadlift", 2, "3-5", 240, "Lighter technique pulls. No grinding."),
                exercise("seated_cable_row", 4, "8-12", 120),
                exercise("triceps_pressdown", 3, "10-15", 75)
            ])
        ],
        requiredTrainingMaxExerciseIDs: ["back_squat", "barbell_bench_press", "conventional_deadlift"]
    )

    private static let advancedPowerlifting = WorkoutProgramTemplate(
        id: "advanced_powerlifting_peak_12",
        version: 1,
        name: "Advanced Powerlifting Peak",
        summary: "A four-day, 12-week competition-lift cycle with distinct volume, technique, and heavy-practice sessions. Uses conservative training maxes and does not prescribe max attempts.",
        category: .powerlifting,
        level: .advanced,
        daysPerWeek: 4,
        defaultProgression: .percentage,
        sessions: [
            .init(dayIndex: 2, name: "Squat + Bench Volume", exercises: [
                exercise("back_squat", 4, "5-6", 210, "Keep 2-3 reps in reserve; use this lighter day to reinforce consistent depth."),
                exercise("barbell_bench_press", 4, "5-6", 180, "Controlled touch and pause; keep every rep repeatable."),
                exercise("chest_supported_row", 3, "8-12", 120),
                exercise("cable_crunch", 3, "10-15", 60)
            ]),
            .init(dayIndex: 4, name: "Bench Intensity + Deadlift Technique", exercises: [
                exercise("barbell_bench_press", 4, "4-5", 210, "Use competition pauses and stop before reps slow into a grind."),
                exercise("conventional_deadlift", 3, "3", 240, "Technique pulls: reset each rep and keep the load clearly submaximal."),
                exercise("lat_pulldown", 3, "8-12", 120),
                exercise("lying_leg_curl", 3, "10-15", 90)
            ]),
            .init(dayIndex: 6, name: "Squat Intensity + Assistance", exercises: [
                exercise("back_squat", 4, "4-5", 240, "Competition stance. Keep heavy practice technically clean; no missed reps."),
                exercise("romanian_deadlift", 3, "6-8", 150),
                exercise("leg_press", 3, "8-12", 150),
                exercise("cable_crunch", 3, "10-15", 60)
            ]),
            .init(dayIndex: 1, name: "Deadlift Intensity + Bench Technique", exercises: [
                exercise("conventional_deadlift", 4, "4-5", 270, "Competition setup. Stop if bar speed or position deteriorates."),
                exercise("barbell_bench_press", 3, "5", 180, "Light paused practice; keep this easier than the intensity day."),
                exercise("seated_cable_row", 3, "8-12", 120),
                exercise("triceps_pressdown", 2, "10-15", 75)
            ])
        ],
        requiredTrainingMaxExerciseIDs: ["back_squat", "barbell_bench_press", "conventional_deadlift"]
    )

    private static let cablesOnlyFoundation = WorkoutProgramTemplate(
        id: "cables_only_foundation_12", version: 1, name: "Cables Only",
        summary: "A four-day hypertrophy plan built entirely around cable stations.",
        category: .cablesOnly, level: .beginner, daysPerWeek: 4, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Upper A", exercises: [exercise("cable_fly", 3, "8-12"), exercise("seated_cable_row", 3, "8-12"), exercise("cable_lateral_raise", 3, "12-20", 60), exercise("triceps_pressdown", 3, "10-15", 75)]),
            .init(dayIndex: 3, name: "Lower A", exercises: [exercise("cable_squat", 3, "8-12", 150), exercise("cable_pull_through", 3, "10-15", 90), exercise("cable_lunge", 3, "8-12", 120), exercise("cable_kickback", 2, "10-15", 75), exercise("cable_crunch", 3, "10-15", 60)]),
            .init(dayIndex: 5, name: "Upper B", exercises: [exercise("cable_fly", 3, "10-15"), exercise("lat_pulldown", 3, "8-12"), exercise("cable_pullover", 3, "10-15", 75), exercise("cable_rear_delt_fly", 3, "12-20", 60), exercise("overhead_triceps_extension", 3, "10-15", 75)]),
            .init(dayIndex: 6, name: "Lower B", exercises: [exercise("cable_squat", 3, "10-15", 150), exercise("cable_romanian_deadlift", 3, "8-12", 120), exercise("cable_lunge", 3, "10-15", 120), exercise("cable_kickback", 2, "12-20", 75), exercise("cable_crunch", 3, "12-20", 60)])
        ], requiredTrainingMaxExerciseIDs: []
    )

    private static let freeWeightsOnlyFoundation = WorkoutProgramTemplate(
        id: "free_weights_only_foundation_12", version: 1, name: "Free Weights Only",
        summary: "A four-day strength and muscle plan using barbells, dumbbells, and bodyweight.",
        category: .freeWeightsOnly, level: .beginner, daysPerWeek: 4, defaultProgression: .rirRepRange,
        sessions: [
            .init(dayIndex: 2, name: "Upper A", exercises: [exercise("barbell_bench_press", 3, "6-10", 180), exercise("single_arm_db_row", 3, "8-12"), exercise("db_shoulder_press", 3, "8-12"), exercise("incline_db_curl", 2, "10-15", 75)]),
            .init(dayIndex: 3, name: "Lower A", exercises: [exercise("back_squat", 3, "6-10", 180), exercise("romanian_deadlift", 3, "8-10", 150), exercise("bulgarian_split_squat", 3, "8-12"), exercise("farmers_carry", 3, "30-60 sec", 90)]),
            .init(dayIndex: 5, name: "Upper B", exercises: [exercise("barbell_overhead_press", 3, "6-10", 150), exercise("pull_up", 3, "6-10", 150), exercise("incline_db_press", 3, "8-12"), exercise("single_arm_db_row", 3, "8-12")]),
            .init(dayIndex: 6, name: "Lower B", exercises: [exercise("conventional_deadlift", 2, "4-6", 210), exercise("back_squat", 3, "8-10", 180), exercise("hip_thrust", 3, "8-12", 150), exercise("bulgarian_split_squat", 3, "8-10")])
        ], requiredTrainingMaxExerciseIDs: ["back_squat", "barbell_bench_press", "conventional_deadlift", "barbell_overhead_press"]
    )
}

struct PersonalWorkoutPlanSeed {
    var plan: WorkoutPlan
    var phases: [WorkoutPhase]
    var weeks: [WorkoutWeek]
    var sessions: [WorkoutSession]
    var prescriptions: [WorkoutExercisePrescription]
}

/// A local-only program imported for the demo owner's personal use. It is
/// intentionally excluded from `WorkoutProgramCatalog.templates` so it can
/// never appear as a public/bundled program choice.
enum PersonalWorkoutPlanCatalog {
    static let planID = UUID(uuidString: "A1000000-0000-0000-0000-0000000000B1")!
    static let name = "BTS Beginner (Private)"

    private struct Movement {
        var id: String
        var name: String
        var bodyPart: String
        var equipment: String
    }

    private struct PrescriptionSeed {
        var movement: Movement
        var sets: Int
        var reps: String
        var restSeconds: Int
        var targetRIR: Int
        var sourceRPE: String
        var toFailure: Bool
    }

    private struct SessionSeed {
        var day: String
        var name: String
        var exercises: [PrescriptionSeed]
    }

    static func makeSeed(createdAt: Date = .now) -> PersonalWorkoutPlanSeed {
        let plan = WorkoutPlan(
            id: planID,
            name: name,
            createdAt: createdAt,
            goal: "Complete the private 12-week beginner bodybuilding transformation program.",
            notes: "Private PDF import for Robert. Five workouts per week. Complete a 5-10 minute general warm-up and exercise-specific warm-up before each session.",
            isActive: false
        )

        let foundation = WorkoutPhase(
            id: UUID(), planID: planID, name: "Foundation Block", order: 0,
            goal: "Master technique and progressively build working volume.", durationWeeks: 5
        )
        let ramping = WorkoutPhase(
            id: UUID(), planID: planID, name: "Ramping Week", order: 1,
            goal: "Introduce the second exercise rotation at low volume.", durationWeeks: 1
        )
        let progression = WorkoutPhase(
            id: UUID(), planID: planID, name: "Progression Block", order: 2,
            goal: "Progress the second rotation with higher volume and controlled high effort.", durationWeeks: 6
        )
        let phases = [foundation, ramping, progression]

        var weeks: [WorkoutWeek] = []
        var sessions: [WorkoutSession] = []
        var prescriptions: [WorkoutExercisePrescription] = []

        for weekNumber in 1...12 {
            let phase = weekNumber <= 5 ? foundation : (weekNumber == 6 ? ramping : progression)
            let week = WorkoutWeek(
                id: UUID(),
                planID: planID,
                phaseID: phase.id,
                weekNumber: weekNumber,
                title: "Week \(weekNumber) · \(phase.name)",
                notes: weekNotes(weekNumber)
            )
            weeks.append(week)

            for (sessionOrder, sourceSession) in sessionSeeds(for: weekNumber).enumerated() {
                let session = WorkoutSession(
                    id: UUID(),
                    weekID: week.id,
                    day: sourceSession.day,
                    name: sourceSession.name,
                    order: sessionOrder,
                    notes: "Complete the general and exercise-specific warm-up before working sets."
                )
                sessions.append(session)

                for (exerciseOrder, source) in sourceSession.exercises.enumerated() {
                    let profile = ExerciseMuscleProfileResolver.profile(
                        name: source.movement.name,
                        bodyPart: source.movement.bodyPart
                    )
                    let effortNote = source.toFailure
                        ? "Source target: early sets RPE \(source.sourceRPE); final set to technical failure (RPE 10)."
                        : "Source target: \(source.sourceRPE)."
                    prescriptions.append(
                        WorkoutExercisePrescription(
                            id: UUID(),
                            sessionID: session.id,
                            exerciseID: source.movement.id,
                            exerciseName: source.movement.name,
                            bodyPart: source.movement.bodyPart,
                            equipment: source.movement.equipment,
                            sets: source.sets,
                            reps: source.reps,
                            restSeconds: source.restSeconds,
                            order: exerciseOrder,
                            notes: effortNote,
                            muscleProfile: profile,
                            targetRIR: source.targetRIR
                        )
                    )
                }
            }
        }

        return PersonalWorkoutPlanSeed(
            plan: plan,
            phases: phases,
            weeks: weeks,
            sessions: sessions,
            prescriptions: prescriptions
        )
    }

    private static func weekNotes(_ week: Int) -> String {
        switch week {
        case 1:
            return "Intro week. Keep most working sets around RPE 6-7 with 3-4 reps in reserve."
        case 2:
            return "Continue the foundation rotation and increase effort slightly while preserving technique."
        case 3...5:
            return "Foundation volume phase. Early sets remain controlled; final sets are moderately harder."
        case 6:
            return "Ramping week. Learn the second exercise rotation with one working set per exercise."
        default:
            return "Progression phase. Follow the listed RIR target and stop failure sets at technical failure."
        }
    }

    private static func sessionSeeds(for week: Int) -> [SessionSeed] {
        week <= 5 ? foundationSessions(week: week) : progressionSessions(week: week)
    }

    private static func foundationSessions(week: Int) -> [SessionSeed] {
        let sets = week <= 2 ? 1 : 2
        func effort(_ harder: Bool) -> (rir: Int, text: String) {
            if week == 1 { return (harder ? 3 : 4, "last set RPE ~\(harder ? 7 : 6)") }
            return (harder ? 2 : 3, week == 2 ? "last set RPE ~\(harder ? 8 : 7)" : "early sets RPE ~7; last set RPE ~\(harder ? 8 : 7)")
        }
        func p(_ key: String, _ reps: String, _ rest: Int, harder: Bool) -> PrescriptionSeed {
            let target = effort(harder)
            return PrescriptionSeed(movement: movement(key), sets: sets, reps: reps, restSeconds: rest, targetRIR: target.rir, sourceRPE: target.text, toFailure: false)
        }

        return [
            SessionSeed(day: "Monday", name: "Upper (Strength Focus)", exercises: [
                p("inclineBarbell", "6-8", 240, harder: false), p("crossoverLadder", "8-10", 90, harder: true),
                p("widePullUp", "8-10", 150, harder: false), p("highCableLateral", "8-10", 90, harder: week != 1),
                p("pendlayDeficit", "6-8", 150, harder: false), p("overheadCableBar", "8-10", 90, harder: true),
                p("bayesianCurl", "8-10", 90, harder: true)
            ]),
            SessionSeed(day: "Tuesday", name: "Lower (Strength Focus)", exercises: [
                p("lyingLegCurl", "8-10", 90, harder: true), p("smithSquat", "6-8", 240, harder: false),
                p("barbellRDL", "6-8", 150, harder: false), p("legExtension", "8-10", 90, harder: true),
                p("standingCalf", "6-8", 90, harder: true), p("cableCrunch", "8-10", 90, harder: true)
            ]),
            SessionSeed(day: "Thursday", name: "Pull (Hypertrophy Focus)", exercises: [
                p("neutralPulldown", "8-10", 150, harder: false), p("chestSupportedMachineRow", "8-10", 150, harder: false),
                p("oneArmRearDelt", "10-12", 90, harder: true), p("machineShrug", "10-12", 90, harder: false),
                p("ezCableCurl", "10-12", 90, harder: true), p("machinePreacher", "12-15", 90, harder: true)
            ]),
            SessionSeed(day: "Friday", name: "Push (Hypertrophy Focus)", exercises: [
                p("benchPress", "8-10", 240, harder: false), p("machineShoulder", "8-10", 150, harder: false),
                p("bottomHalfDBFly", "10-12", 90, harder: true), p("highCableLateral", "10-12", 90, harder: true),
                p("overheadCableBar", "10-12", 90, harder: true), p("cableTricepsKickback", "12-15", 90, harder: true),
                p("lyingLegRaise", "10-20", 90, harder: true)
            ]),
            SessionSeed(day: "Saturday", name: "Legs (Hypertrophy Focus)", exercises: [
                p("legPress", "8-10", 150, harder: false), p("seatedLegCurl", "10-12", 90, harder: week != 1),
                p("walkingLunge", "8-10", 150, harder: true), p("hipAbduction", "10-12", 90, harder: week != 1),
                p("standingCalf", "10-12", 90, harder: true)
            ])
        ]
    }

    private static func progressionSessions(week: Int) -> [SessionSeed] {
        let isRamp = week == 6
        func p(_ key: String, _ sets: Int, _ reps: String, _ rest: Int, lastRPE: Int, failure: Bool = false) -> PrescriptionSeed {
            let resolvedSets = isRamp ? 1 : sets
            let resolvedRPE = isRamp ? (lastRPE >= 9 ? 7 : 6) : lastRPE
            let rir = max(0, 10 - resolvedRPE)
            let source = isRamp ? "last set RPE ~\(resolvedRPE)" : (failure ? "RPE 8-9 before final set" : "last set RPE ~\(lastRPE == 8 ? "7-8" : "8-9")")
            return PrescriptionSeed(movement: movement(key), sets: resolvedSets, reps: reps, restSeconds: rest, targetRIR: rir, sourceRPE: source, toFailure: !isRamp && failure)
        }

        return [
            SessionSeed(day: "Monday", name: "Upper (Strength Focus)", exercises: [
                p("inclineDB", 3, "8-10", 240, lastRPE: 8), p("pecDeck", 2, "10-12", 90, lastRPE: 9),
                p("dualHandlePulldown", 3, "10-12", 150, lastRPE: 8), p("highCableLateral", 2, "10-12", 90, lastRPE: 10, failure: true),
                p("smithRow", 2, "8-10", 150, lastRPE: 8), p("overheadCableBar", 2, "10-12", 90, lastRPE: 10, failure: true),
                p("bayesianCurl", 2, "10-12", 90, lastRPE: 10, failure: true)
            ]),
            SessionSeed(day: "Tuesday", name: "Lower (Strength Focus)", exercises: [
                p("lyingLegCurl", 2, "10-12", 90, lastRPE: 9), p("elevatedSmithLunge", 3, "8-10", 240, lastRPE: 8),
                p("hyperextension45", 3, "8-10", 150, lastRPE: 8), p("legExtension", 2, "10-12", 90, lastRPE: 10, failure: true),
                p("legPressCalf", 2, "8-10", 90, lastRPE: 10, failure: true), p("machineCrunch", 2, "10-12", 90, lastRPE: 10, failure: true)
            ]),
            SessionSeed(day: "Thursday", name: "Pull (Hypertrophy Focus)", exercises: [
                p("leanBackPulldown", 2, "10-12", 150, lastRPE: 8), p("chestSupportedTBar", 3, "10-12", 150, lastRPE: 10, failure: true),
                p("oneArmRearDelt", 2, "12-15", 90, lastRPE: 10, failure: true), p("pausedShrugIn", 2, "12-15", 90, lastRPE: 9),
                p("ropeHammerCurl", 3, "12-15", 90, lastRPE: 9), p("concentrationCurl", 2, "15-20", 90, lastRPE: 10, failure: true)
            ]),
            SessionSeed(day: "Friday", name: "Push (Hypertrophy Focus)", exercises: [
                p("machineChest", 3, "10-12", 240, lastRPE: 8), p("seatedDBShoulder", 2, "10-12", 150, lastRPE: 8),
                p("bottomHalfCableFly", 2, "12-15", 90, lastRPE: 10, failure: true), p("highCableLateral", 2, "12-15", 90, lastRPE: 10, failure: true),
                p("ezSkullCrusher", 3, "12-15", 90, lastRPE: 9), p("straightBarPressdown", 2, "15-20", 90, lastRPE: 10, failure: true),
                p("abWheel", 2, "12-15", 90, lastRPE: 10, failure: true)
            ]),
            SessionSeed(day: "Saturday", name: "Legs (Hypertrophy Focus)", exercises: [
                p("hackSquat", 3, "10-12", 150, lastRPE: 8), p("seatedLegCurl", 2, "12-15", 90, lastRPE: 10, failure: true),
                p("walkingLunge", 2, "10-12", 150, lastRPE: 8), p("hipAbduction", 2, "12-15", 90, lastRPE: 10, failure: true),
                p("standingCalf", 3, "12-15", 90, lastRPE: 10, failure: true)
            ])
        ]
    }

    private static func movement(_ key: String) -> Movement {
        guard let movement = movements[key] else {
            assertionFailure("Unknown private workout movement: \(key)")
            return Movement(
                id: "private_unavailable_\(key)",
                name: "Unavailable exercise",
                bodyPart: "Other",
                equipment: "Other"
            )
        }
        return movement
    }

    private static let movements: [String: Movement] = [
        "inclineBarbell": .init(id: "private_bts_incline_barbell_press", name: "45° Incline Barbell Press", bodyPart: "Upper Chest", equipment: "Barbell"),
        "crossoverLadder": .init(id: "private_bts_cable_crossover_ladder", name: "Cable Crossover Ladder", bodyPart: "Chest", equipment: "Cable"),
        "widePullUp": .init(id: "private_bts_wide_grip_pull_up", name: "Wide-Grip Pull-Up", bodyPart: "Lats", equipment: "Bodyweight"),
        "highCableLateral": .init(id: "private_bts_high_cable_lateral_raise", name: "High-Cable Lateral Raise", bodyPart: "Side Delts", equipment: "Cable"),
        "pendlayDeficit": .init(id: "private_bts_pendlay_deficit_row", name: "Pendlay Deficit Row", bodyPart: "Upper Back", equipment: "Barbell"),
        "overheadCableBar": .init(id: "private_bts_overhead_cable_triceps_bar", name: "Overhead Cable Triceps Extension (Bar)", bodyPart: "Triceps", equipment: "Cable"),
        "bayesianCurl": .init(id: "cable_bayesian_curl", name: "Bayesian Cable Curl", bodyPart: "Biceps", equipment: "Cable"),
        "lyingLegCurl": .init(id: "lying_leg_curl", name: "Lying Leg Curl", bodyPart: "Hamstrings", equipment: "Machine"),
        "smithSquat": .init(id: "machine_smith_back_squat", name: "Smith Machine Squat", bodyPart: "Quads", equipment: "Machine"),
        "barbellRDL": .init(id: "romanian_deadlift", name: "Barbell RDL", bodyPart: "Hamstrings", equipment: "Barbell"),
        "legExtension": .init(id: "leg_extension", name: "Leg Extension", bodyPart: "Quads", equipment: "Machine"),
        "standingCalf": .init(id: "machine_standing_calf_raise", name: "Standing Calf Raise", bodyPart: "Calves", equipment: "Machine"),
        "cableCrunch": .init(id: "cable_crunch", name: "Cable Crunch", bodyPart: "Core", equipment: "Cable"),
        "neutralPulldown": .init(id: "machine_neutral_grip_pulldown", name: "Neutral-Grip Lat Pulldown", bodyPart: "Lats", equipment: "Cable"),
        "chestSupportedMachineRow": .init(id: "chest_supported_row", name: "Chest-Supported Machine Row", bodyPart: "Upper Back", equipment: "Machine"),
        "oneArmRearDelt": .init(id: "private_bts_one_arm_45_cable_rear_delt", name: "1-Arm 45° Cable Rear Delt Flye", bodyPart: "Rear Delts", equipment: "Cable"),
        "machineShrug": .init(id: "machine_shrug", name: "Machine Shrug", bodyPart: "Traps", equipment: "Machine"),
        "ezCableCurl": .init(id: "private_bts_ez_bar_cable_curl", name: "EZ-Bar Cable Curl", bodyPart: "Biceps", equipment: "Cable"),
        "machinePreacher": .init(id: "machine_preacher_curl", name: "Machine Preacher Curl", bodyPart: "Biceps", equipment: "Machine"),
        "benchPress": .init(id: "barbell_bench_press", name: "Barbell Bench Press", bodyPart: "Chest", equipment: "Barbell"),
        "machineShoulder": .init(id: "machine_shoulder_press", name: "Machine Shoulder Press", bodyPart: "Shoulders", equipment: "Machine"),
        "bottomHalfDBFly": .init(id: "private_bts_bottom_half_db_fly", name: "Bottom-Half DB Flye", bodyPart: "Chest", equipment: "Dumbbell"),
        "cableTricepsKickback": .init(id: "private_bts_cable_triceps_kickback", name: "Cable Triceps Kickback", bodyPart: "Triceps", equipment: "Cable"),
        "lyingLegRaise": .init(id: "private_bts_lying_leg_raise", name: "Lying Leg Raise", bodyPart: "Core", equipment: "Bodyweight"),
        "legPress": .init(id: "leg_press", name: "Leg Press", bodyPart: "Quads/Glutes", equipment: "Machine"),
        "seatedLegCurl": .init(id: "seated_leg_curl", name: "Seated Leg Curl", bodyPart: "Hamstrings", equipment: "Machine"),
        "walkingLunge": .init(id: "dumbbell_walking_lunge", name: "Walking Lunge", bodyPart: "Quads/Glutes", equipment: "Dumbbell"),
        "hipAbduction": .init(id: "machine_hip_abductor", name: "Machine Hip Abduction", bodyPart: "Glutes", equipment: "Machine"),
        "inclineDB": .init(id: "incline_db_press", name: "45° Incline DB Press", bodyPart: "Upper Chest", equipment: "Dumbbell"),
        "pecDeck": .init(id: "pec_deck", name: "Pec Deck", bodyPart: "Chest", equipment: "Machine"),
        "dualHandlePulldown": .init(id: "private_bts_dual_handle_lat_pulldown", name: "Dual-Handle Lat Pulldown", bodyPart: "Lats/Mid Back", equipment: "Cable"),
        "smithRow": .init(id: "private_bts_smith_machine_row", name: "Smith Machine Row", bodyPart: "Upper Back", equipment: "Machine"),
        "elevatedSmithLunge": .init(id: "private_bts_elevated_smith_lunge", name: "Smith Machine Static Lunge w/ Elevated Front Foot", bodyPart: "Quads/Glutes", equipment: "Machine"),
        "hyperextension45": .init(id: "private_bts_45_hyperextension", name: "45° Hyperextension", bodyPart: "Glutes/Hamstrings/Lower Back", equipment: "Bodyweight"),
        "legPressCalf": .init(id: "private_bts_leg_press_calf_press", name: "Leg Press Calf Press", bodyPart: "Calves", equipment: "Machine"),
        "machineCrunch": .init(id: "machine_abdominal_crunch", name: "Machine Crunch", bodyPart: "Core", equipment: "Machine"),
        "leanBackPulldown": .init(id: "private_bts_lean_back_lat_pulldown", name: "Lean-Back Lat Pulldown", bodyPart: "Lats/Mid Back", equipment: "Cable"),
        "chestSupportedTBar": .init(id: "machine_t_bar_row", name: "Chest-Supported T-Bar Row", bodyPart: "Upper Back", equipment: "Machine"),
        "pausedShrugIn": .init(id: "private_bts_cable_paused_shrug_in", name: "Cable Paused Shrug-In", bodyPart: "Traps", equipment: "Cable"),
        "ropeHammerCurl": .init(id: "cable_rope_hammer_curl", name: "Cable Rope Hammer Curl", bodyPart: "Biceps/Forearms", equipment: "Cable"),
        "concentrationCurl": .init(id: "dumbbell_concentration_curl", name: "DB Concentration Curl", bodyPart: "Biceps", equipment: "Dumbbell"),
        "machineChest": .init(id: "machine_chest_press", name: "Machine Chest Press", bodyPart: "Chest", equipment: "Machine"),
        "seatedDBShoulder": .init(id: "db_shoulder_press", name: "Seated DB Shoulder Press", bodyPart: "Shoulders", equipment: "Dumbbell"),
        "bottomHalfCableFly": .init(id: "private_bts_bottom_half_seated_cable_fly", name: "Bottom-Half Seated Cable Flye", bodyPart: "Chest", equipment: "Cable"),
        "ezSkullCrusher": .init(id: "private_bts_ez_bar_skull_crusher", name: "EZ-Bar Skull Crusher", bodyPart: "Triceps", equipment: "Barbell"),
        "straightBarPressdown": .init(id: "cable_straight_bar_pushdown", name: "Triceps Pressdown (Bar)", bodyPart: "Triceps", equipment: "Cable"),
        "abWheel": .init(id: "private_bts_ab_wheel_rollout", name: "Ab Wheel Rollout", bodyPart: "Core", equipment: "Other"),
        "hackSquat": .init(id: "hack_squat", name: "Hack Squat", bodyPart: "Quads", equipment: "Machine")
    ]
}
