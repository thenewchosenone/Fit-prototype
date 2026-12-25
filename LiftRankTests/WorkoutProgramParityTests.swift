import XCTest
@testable import LiftRank

final class WorkoutProgramParityTests: XCTestCase {
    private struct TemplateReference: Decodable {
        let templateID: String
        let name: String
        let currentVersion: Int
        let archivedVersions: [Int]
        let cases: [Enrollment]
    }

    private struct Enrollment: Decodable {
        let options: Options
        let prescriptionCount: Int
        let samples: [Sample]
    }

    private struct Options: Decodable {
        let startDate: String
        let unit: UnitSystem
        let method: WorkoutProgressionMethod
        let scheduledWeekdays: [Int]
        let trainingMaxKilograms: [String: Double]
    }

    private struct Sample: Decodable {
        let week: Int
        let sessionOrder: Int
        let expected: Fields
    }

    private struct Fields: Decodable, Equatable {
        let exerciseID: String
        let exerciseName: String
        let bodyPart: String
        let equipment: String
        let sets: Int
        let reps: String
        let restSeconds: Int
        let order: Int
        let notes: String
        let substitutionExerciseIDs: [String]?
        let muscleProfile: ExerciseMuscleProfile?
        let targetRIR: Int?
        let trainingMaxPercentage: Double?
        let targetLoadKilograms: Double?

        init(_ prescription: WorkoutExercisePrescription) {
            exerciseID = prescription.exerciseID
            exerciseName = prescription.exerciseName
            bodyPart = prescription.bodyPart
            equipment = prescription.equipment
            sets = prescription.sets
            reps = prescription.reps
            restSeconds = prescription.restSeconds
            order = prescription.order
            notes = prescription.notes
            substitutionExerciseIDs = prescription.substitutionExerciseIDs
            muscleProfile = prescription.muscleProfile
            targetRIR = prescription.targetRIR
            trainingMaxPercentage = prescription.trainingMaxPercentage
            targetLoadKilograms = prescription.targetLoadKilograms
        }
    }

    @MainActor
    func testWebsiteProgramReferenceMatrix() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "program-reference", withExtension: "json"))
        let references = try JSONDecoder().decode([TemplateReference].self, from: Data(contentsOf: file))
        let current = WorkoutProgramCatalog.templates.flatMap { WorkoutProgramCatalog.scheduleVariants(for: $0) }
        XCTAssertEqual(Set(current.map(\.id)), Set(references.map(\.templateID)))
        XCTAssertEqual(references.count, 28)
        XCTAssertEqual(references.flatMap(\.archivedVersions).count, 14)
        let selectable = Set(MockData.selectableTrainingExercises.map(\.id))
        var totals = (cases: 0, samples: 0, prescriptions: 0)

        for reference in references {
            let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: reference.templateID))
            XCTAssertEqual(template.version, reference.currentVersion, template.id)
            XCTAssertEqual(template.name, reference.name, template.id)
            XCTAssertEqual(Set(template.availableProgressionMethods), Set(reference.cases.map(\.options.method)))
            for version in reference.archivedVersions {
                XCTAssertEqual(WorkoutProgramCatalog.template(id: template.id, version: version)?.version, version)
            }
            XCTAssertNil(WorkoutProgramCatalog.template(id: template.id, version: template.version + 1))

            for enrollment in reference.cases {
                let options = enrollment.options
                let context = "\(template.id) · \(options.method.rawValue)"
                let dateParts = options.startDate.split(separator: "-").compactMap { Int($0) }
                XCTAssertEqual(dateParts.count, 3)
                let start = try XCTUnwrap(Calendar.current.date(from: DateComponents(
                    year: dateParts[0], month: dateParts[1], day: dateParts[2]
                )))
                let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
                let store = ProgramStore(repository: repository)
                let plan = try XCTUnwrap(store.startProgram(
                    template: template, startDate: start, scheduledWeekdays: options.scheduledWeekdays,
                    method: options.method, preferredUnit: options.unit, trainingMaxKilograms: options.trainingMaxKilograms
                ), context)
                let settings = try XCTUnwrap(repository.workoutPlanProgressionSettings.first)
                XCTAssertEqual(settings.sourceTemplateVersion, reference.currentVersion, context)
                XCTAssertEqual(settings.scheduledWeekdays, options.scheduledWeekdays, context)
                XCTAssertEqual(settings.startedAt, start, context)
                let prescriptions = repository.workoutPrescriptions
                XCTAssertEqual(prescriptions.count, enrollment.prescriptionCount, context)
                XCTAssertTrue(prescriptions.allSatisfy { selectable.contains($0.exerciseID) }, context)
                XCTAssertTrue(prescriptions.allSatisfy { ($0.substitutionExerciseIDs ?? []).allSatisfy(selectable.contains) }, context)
                totals.cases += 1
                totals.prescriptions += prescriptions.count

                for sample in enrollment.samples {
                    let week = try XCTUnwrap(repository.workoutWeeks.first { $0.planID == plan.id && $0.weekNumber == sample.week })
                    let session = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == week.id && $0.order == sample.sessionOrder })
                    let draft = try XCTUnwrap(prescriptions.first { $0.sessionID == session.id && $0.order == 0 })
                    let preview = try XCTUnwrap(repository.programPrescription(
                        template.sessions[sample.sessionOrder].exercises[0],
                        sessionID: UUID(), order: 0, templateID: template.id, templateVersion: template.version,
                        sessionIndex: sample.sessionOrder, exerciseIndex: 0, week: sample.week,
                        method: options.method, trainingMaxKilograms: options.trainingMaxKilograms
                    ))
                    XCTAssertEqual(Fields(draft), sample.expected, "\(context), week \(sample.week)")
                    XCTAssertEqual(Fields(preview), Fields(draft), "\(context), week \(sample.week)")
                    totals.samples += 1
                }
            }
        }
        XCTAssertEqual(totals.cases, 87)
        XCTAssertEqual(totals.samples, 261)
        XCTAssertEqual(totals.prescriptions, 20_904)
    }

    @MainActor
    func testSavedVersionsPreserveEditedSkippedAndCompletedWorkAcrossProgressionChanges() throws {
        let id = "bodybuilding_transformation_intermediate_advanced_12"
        for version in 1...2 {
            let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: id, version: version))
            let persistence = InMemoryWorkoutPersistenceStore()
            let repository = DemoRepository(workoutPersistenceStore: persistence)
            let start = Calendar.current.startOfDay(for: .now)
            let plan = repository.startWorkoutProgram(
                template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
                method: .fixed, preferredUnit: .kilograms, trainingMaxKilograms: [:]
            )
            let weekSix = try XCTUnwrap(repository.workoutWeeks.first { $0.weekNumber == 6 })
            let sessions = repository.workoutSessions.filter { $0.weekID == weekSix.id }.sorted { $0.order < $1.order }
            let edited = sessions[0]
            let skipped = sessions[1]
            let completed = sessions[2]
            var customized = try XCTUnwrap(repository.workoutPrescriptions.first { $0.sessionID == edited.id && $0.order == 0 })
            customized.exerciseID = "barbell_bench_press"
            customized.notes = "Use shorter range."
            customized.reps = "5"
            repository.updateWorkoutPrescription(customized)
            repository.setWorkoutSessionOutcome(skipped, outcome: .skipped)
            let recorded = CompletedWorkout(
                id: UUID(), source: .planned, sourceSessionID: completed.id, sourcePlanID: plan.id,
                name: completed.name, dayLabel: completed.day, startedAt: start, completedAt: start,
                duration: 0, effort: 0, notes: "Recorded workout", gymID: nil, bodyweight: nil,
                unit: .kilograms, exercises: [], sets: [], linkedSubmissionIDs: []
            )
            repository.completedWorkouts.append(recorded)
            let protected = repository.workoutPrescriptions.filter { [skipped.id, completed.id].contains($0.sessionID) }
            repository.persistWorkoutSnapshot()

            let restored = DemoRepository(workoutPersistenceStore: persistence)
            XCTAssertTrue(ProgramStore(repository: restored).changeProgression(
                planID: plan.id, method: .rirRepRange, trainingMaxKilograms: [:]
            ))
            XCTAssertEqual(restored.workoutPlanProgressionSettings.first?.sourceTemplateVersion, version)
            XCTAssertEqual(restored.workoutPrescriptions.first { $0.id == customized.id }, customized)
            XCTAssertEqual(restored.workoutPrescriptions.filter { [skipped.id, completed.id].contains($0.sessionID) }, protected)
            XCTAssertEqual(restored.workoutSessions.first { $0.id == skipped.id }?.outcome, .skipped)
            XCTAssertEqual(restored.completedWorkouts.first { $0.id == recorded.id }, recorded)
            XCTAssertEqual(restored.workoutPrescriptions.first { $0.sessionID == edited.id && $0.order == 1 }?.targetRIR, 2)

            restored.workoutPlanProgressionSettings[0].sourceTemplateVersion = 99
            let settingsBefore = restored.workoutPlanProgressionSettings
            let prescriptionsBefore = restored.workoutPrescriptions
            XCTAssertFalse(ProgramStore(repository: restored).changeProgression(
                planID: plan.id, method: .fixed, trainingMaxKilograms: [:]
            ))
            XCTAssertEqual(restored.workoutPlanProgressionSettings, settingsBefore)
            XCTAssertEqual(restored.workoutPrescriptions, prescriptionsBefore)
        }
    }

    @MainActor
    func testRotationPerSideTargetsAndCalendarWeekBoundary() throws {
        let template = try XCTUnwrap(WorkoutProgramCatalog.template(id: "bodybuilding_transformation_intermediate_advanced_12"))
        let repository = DemoRepository(workoutPersistenceStore: InMemoryWorkoutPersistenceStore())
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5)))
        let plan = try XCTUnwrap(ProgramStore(repository: repository).startProgram(
            template: template, startDate: start, scheduledWeekdays: template.sessions.map(\.dayIndex),
            method: .fixed, preferredUnit: .kilograms, trainingMaxKilograms: [:]
        ))
        let nextWeek = try XCTUnwrap(calendar.date(byAdding: .day, value: 7, to: start))
        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id, at: nextWeek.addingTimeInterval(-1))?.weekNumber, 1)
        XCTAssertEqual(repository.currentProgramWeek(planID: plan.id, at: nextWeek)?.weekNumber, 2)
        let settings = try XCTUnwrap(repository.workoutPlanProgressionSettings.first)
        let encoded = try JSONEncoder().encode(settings)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["startedAt"] as? Double, start.timeIntervalSinceReferenceDate)
        XCTAssertEqual(try JSONDecoder().decode(WorkoutPlanProgressionSettings.self, from: encoded), settings)

        let weekFive = try XCTUnwrap(repository.workoutWeeks.first { $0.weekNumber == 5 })
        let weekSix = try XCTUnwrap(repository.workoutWeeks.first { $0.weekNumber == 6 })
        let oldPull = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekFive.id && $0.order == 2 })
        let newPull = try XCTUnwrap(repository.workoutSessions.first { $0.weekID == weekSix.id && $0.order == 2 })
        let firstIDs = repository.workoutPrescriptions.filter { $0.sessionID == oldPull.id }.map(\.exerciseID)
        let next = repository.workoutPrescriptions.filter { $0.sessionID == newPull.id }.sorted { $0.order < $1.order }
        XCTAssertEqual(next.count, 7)
        XCTAssertNotEqual(next.map(\.exerciseID), firstIDs)
        XCTAssertEqual(next[2].exerciseID, "seated_cable_row")
        XCTAssertEqual(next.last?.exerciseID, "dumbbell_concentration_curl")
        XCTAssertTrue(next.last?.reps.hasSuffix("/arm") == true)
    }
}
