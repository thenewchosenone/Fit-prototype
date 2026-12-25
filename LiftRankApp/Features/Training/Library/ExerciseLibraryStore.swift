import Foundation

struct ExerciseLibrarySection: Identifiable {
    var id: String { letter }
    let letter: String
    let results: [ExerciseSearchResult]
}

struct ExerciseLibraryPresentation {
    static let empty = ExerciseLibraryPresentation(results: [], sections: [])
    let results: [ExerciseSearchResult]
    let sections: [ExerciseLibrarySection]
}

enum ExerciseLibrarySectioning {
    static func sections(for results: [ExerciseSearchResult]) -> [ExerciseLibrarySection] {
        let grouped = Dictionary(grouping: results.sorted {
            $0.exercise.name.localizedStandardCompare($1.exercise.name) == .orderedAscending
        }) { result in
            result.exercise.name.first.map { String($0).uppercased() } ?? "#"
        }
        return grouped.keys.sorted().map {
            ExerciseLibrarySection(letter: $0, results: grouped[$0] ?? [])
        }
    }
}

enum ExerciseLibraryBodyArea: String, CaseIterable, Hashable, Identifiable {
    case upperBody = "Upper body"
    case lowerBody = "Lower body"
    case core = "Core"
    case fullBody = "Full body"

    var id: String { rawValue }
}

enum ExerciseLibraryFilterCategory: String, Hashable {
    case bodyAreas
    case primaryMuscles
    case equipment
    case movementTypes
    case trackingTypes
}

struct ExerciseLibraryFilterChip: Identifiable {
    let category: ExerciseLibraryFilterCategory
    let title: String
    var id: String { category.rawValue }
}

struct ExerciseLibraryFilterSelection: Equatable {
    var bodyAreas: Set<ExerciseLibraryBodyArea> = []
    var primaryMuscles: Set<ExerciseMuscleRegion> = []
    var equipment: Set<String> = []
    var movementTypes: Set<String> = []
    var trackingTypes: Set<String> = []

    var isEmpty: Bool { activeCategoryCount == 0 }

    var activeCategoryCount: Int {
        [!bodyAreas.isEmpty, !primaryMuscles.isEmpty, !equipment.isEmpty, !movementTypes.isEmpty, !trackingTypes.isEmpty]
            .filter { $0 }
            .count
    }

    var activeChips: [ExerciseLibraryFilterChip] {
        var chips: [ExerciseLibraryFilterChip] = []
        if !bodyAreas.isEmpty {
            chips.append(.init(category: .bodyAreas, title: summary("Area", values: bodyAreas.map(\.rawValue))))
        }
        if !primaryMuscles.isEmpty {
            chips.append(.init(category: .primaryMuscles, title: summary("Muscle", values: primaryMuscles.map(\.displayName))))
        }
        if !equipment.isEmpty {
            chips.append(.init(category: .equipment, title: summary("Equipment", values: Array(equipment))))
        }
        if !movementTypes.isEmpty {
            chips.append(.init(category: .movementTypes, title: summary("Movement", values: Array(movementTypes))))
        }
        if !trackingTypes.isEmpty {
            chips.append(.init(category: .trackingTypes, title: summary("Tracking", values: Array(trackingTypes))))
        }
        return chips
    }

    func matches(_ exercise: TrainingExerciseCatalogItem) -> Bool {
        let primary = Set(exercise.resolvedMuscleProfile.primary)
        let areaMatch = bodyAreas.isEmpty || bodyAreas.contains { area in
            switch area {
            case .upperBody:
                return !primary.isDisjoint(with: [
                    .neck, .upperChest, .chest, .lowerChest, .frontDelts, .sideDelts,
                    .rearDelts, .biceps, .triceps, .forearms, .traps, .upperBack, .lats
                ])
            case .lowerBody:
                return !primary.isDisjoint(with: [.glutes, .adductors, .quads, .hamstrings, .calves, .tibialis])
            case .core:
                return !primary.isDisjoint(with: [.abs, .obliques, .spinalErectors])
            case .fullBody:
                return primary.contains(.fullBody)
            }
        }
        return areaMatch &&
            (primaryMuscles.isEmpty || !primary.isDisjoint(with: primaryMuscles)) &&
            (equipment.isEmpty || equipment.contains(exercise.equipmentGroup)) &&
            (movementTypes.isEmpty || movementTypes.contains(exercise.movementType)) &&
            (trackingTypes.isEmpty || trackingTypes.contains(exercise.trackingType))
    }

    mutating func clear(category: ExerciseLibraryFilterCategory) {
        switch category {
        case .bodyAreas: bodyAreas.removeAll()
        case .primaryMuscles: primaryMuscles.removeAll()
        case .equipment: equipment.removeAll()
        case .movementTypes: movementTypes.removeAll()
        case .trackingTypes: trackingTypes.removeAll()
        }
    }

    private func summary(_ label: String, values: [String]) -> String {
        let sorted = values.sorted()
        guard let first = sorted.first else { return label }
        return sorted.count == 1 ? first : "\(label): \(first) +\(sorted.count - 1)"
    }
}

@MainActor
final class ExerciseLibraryStore {
    private let repository: any ExerciseRepository
    private let bundledExercisesProvider: () -> [TrainingExerciseCatalogItem]
    private var cachedBundledExercises: [TrainingExerciseCatalogItem]?
    private var cachedExercisesRevision: Int?
    private var cachedExercises: [TrainingExerciseCatalogItem]?
    private var cachedSearchSignature: SearchSignature?
    private var cachedSearchResults: [ExerciseSearchResult]?
    private var cachedSearchSections: [ExerciseLibrarySection]?
    private var cachedSubstitutionRecommendations: [SubstitutionSignature: [ExerciseSubstitutionRecommendation]] = [:]
    private let makeID: () -> UUID
    private var cachedUserID: UUID

    private struct SubstitutionSignature: Hashable {
        let exerciseID: String
        let equipmentFilter: [String]
        let limit: Int
        let customExercisesRevision: Int
    }

    init(
        repository: any ExerciseRepository,
        bundledExercises: @escaping () -> [TrainingExerciseCatalogItem] = { MockData.trainingExerciseLibrary },
        makeID: @escaping () -> UUID = { UUID() }
    ) {
        self.repository = repository
        self.bundledExercisesProvider = bundledExercises
        self.makeID = makeID
        self.cachedUserID = repository.currentProfile.id
    }

    func prewarmBundledExercises() {
        guard cachedBundledExercises == nil else { return }
        let provider = bundledExercisesProvider
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let exercises = provider()
            DispatchQueue.main.async {
                guard let self, self.cachedBundledExercises == nil else { return }
                self.cachedBundledExercises = exercises
            }
        }
    }

    var customExercises: [TrainingExerciseCatalogItem] {
        resetAccountScopedExercisesIfNeeded()
        return repository.customTrainingExercises
    }

    var customExercisesRevision: Int { repository.customTrainingExercisesRevision }

    var pickerExercises: [TrainingExerciseCatalogItem] {
        MockData.trainingPickerExercises + customExercises
    }

    func exerciseForSelection(id: String) -> TrainingExerciseCatalogItem? {
        MockData.pickerExercise(id: id) ?? customExercises.first { $0.id == id }
    }

    var exercises: [TrainingExerciseCatalogItem] {
        resetAccountScopedExercisesIfNeeded()
        let revision = repository.customTrainingExercisesRevision
        if let cachedExercises, cachedExercisesRevision == revision {
            return cachedExercises
        }
        let exercises = bundledExercises + repository.customTrainingExercises
        cachedExercises = exercises
        cachedExercisesRevision = revision
        return exercises
    }

    private var bundledExercises: [TrainingExerciseCatalogItem] {
        if let cachedBundledExercises { return cachedBundledExercises }
        let exercises = bundledExercisesProvider()
        cachedBundledExercises = exercises
        return exercises
    }

    func search(
        query: String,
        filters: ExerciseLibraryFilterSelection? = nil,
        excludingIDs: Set<String> = []
    ) -> [ExerciseSearchResult] {
        resetAccountScopedExercisesIfNeeded()
        let signature = SearchSignature(
            query: query,
            filters: filters,
            excludingIDs: excludingIDs,
            customExercisesRevision: repository.customTrainingExercisesRevision
        )
        if cachedSearchSignature == signature, let cachedSearchResults {
            return cachedSearchResults
        }
        let discoverable = exercises.filter { !MockData.isRetiredExercise($0.id) }
        let results = ExerciseCatalogSearch.search(exercises: discoverable, query: query)
            .filter { !excludingIDs.contains($0.exercise.id) }
            .filter { filters?.matches($0.exercise) ?? true }
        cachedSearchSignature = signature
        cachedSearchResults = results
        cachedSearchSections = nil
        return results
    }

    func searchPresentation(
        query: String,
        filters: ExerciseLibraryFilterSelection? = nil,
        excludingIDs: Set<String> = []
    ) -> ExerciseLibraryPresentation {
        let results = search(query: query, filters: filters, excludingIDs: excludingIDs)
        if let cachedSearchSections {
            return ExerciseLibraryPresentation(results: results, sections: cachedSearchSections)
        }
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sections = cleanQuery.isEmpty
            ? ExerciseLibrarySectioning.sections(for: results)
            : (results.isEmpty ? [] : [ExerciseLibrarySection(letter: "Search results", results: results)])
        cachedSearchSections = sections
        return ExerciseLibraryPresentation(results: results, sections: sections)
    }

    func substitutionRecommendations(
        for exercise: TrainingExerciseCatalogItem,
        equipmentFilter: Set<String> = [],
        limit: Int = 8
    ) -> [ExerciseSubstitutionRecommendation] {
        resetAccountScopedExercisesIfNeeded()
        let signature = SubstitutionSignature(
            exerciseID: exercise.id,
            equipmentFilter: equipmentFilter.sorted(),
            limit: limit,
            customExercisesRevision: repository.customTrainingExercisesRevision
        )
        if let cached = cachedSubstitutionRecommendations[signature] {
            return cached
        }

        let recommendations: [ExerciseSubstitutionRecommendation] = pickerExercises
            .filter { $0.id != exercise.id }
            .filter { equipmentFilter.isEmpty || equipmentFilter.contains($0.equipmentGroup) }
            .compactMap { candidate in
                let primaryOverlap = overlapScore(
                    exercise.resolvedMuscleProfile.primary,
                    candidate.resolvedMuscleProfile.primary
                )
                let secondaryOverlap = overlapScore(
                    exercise.resolvedMuscleProfile.secondary,
                    candidate.resolvedMuscleProfile.secondary
                )
                let movementMatch = exercise.movementPattern == candidate.movementPattern && exercise.movementPattern != .other ? 1.0 : 0.0
                let equipmentMatch = exercise.equipment == candidate.equipment ? 1.0 : 0.0
                let trackingMatch = trackingCompatibility(base: exercise.trackingType, candidate: candidate.trackingType)
                let rankingMatch = rankingCompatibility(base: exercise.rankingExerciseID, candidate: candidate.rankingExerciseID)
                let difficultyDistance = Double(abs(exercise.difficulty.rawValue - candidate.difficulty.rawValue))
                let difficultyScore = max(0, 1 - (difficultyDistance / 2))
                let score = (primaryOverlap * 0.34) +
                    (movementMatch * 0.25) +
                    (secondaryOverlap * 0.12) +
                    (equipmentMatch * 0.09) +
                    (trackingMatch * 0.10) +
                    (rankingMatch * 0.05) +
                    (difficultyScore * 0.05)
                guard score >= 0.35 else { return nil }
                let reasons = substitutionReasons(
                    base: exercise,
                    candidate: candidate,
                    movementMatch: movementMatch > 0,
                    equipmentMatch: equipmentMatch > 0,
                    trackingMatch: trackingMatch >= 0.75,
                    rankingMatch: rankingMatch > 0
                )
                guard !reasons.isEmpty else { return nil }
                return ExerciseSubstitutionRecommendation(exercise: candidate, score: score, reasons: reasons)
            }
            .sorted {
                if $0.score == $1.score { return $0.exercise.name < $1.exercise.name }
                return $0.score > $1.score
            }
            .prefix(limit)
            .map { $0 }

        cachedSubstitutionRecommendations[signature] = recommendations
        return recommendations
    }

    @discardableResult
    func createCustomExercise(
        name: String,
        bodyPart: String,
        equipment: String,
        trackingType: String,
        primaryMuscles: [ExerciseMuscleRegion] = [],
        secondaryMuscles: [ExerciseMuscleRegion] = []
    ) -> TrainingExerciseCatalogItem? {
        resetAccountScopedExercisesIfNeeded()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }

        let fallbackProfile = ExerciseMuscleProfileResolver.profile(name: cleanName, bodyPart: bodyPart)
        let selectedPrimary = primaryMuscles.isEmpty ? fallbackProfile.primary : primaryMuscles
        let selectedSecondary = secondaryMuscles.filter { !selectedPrimary.contains($0) }
        let hasFront = selectedPrimary.contains { !$0.isBackFacing && $0 != .fullBody }
        let hasBack = selectedPrimary.contains { $0.isBackFacing }
        let orientation: ExerciseMuscleMapOrientation = selectedPrimary.contains(.fullBody) || (hasFront && hasBack)
            ? .split
            : (hasBack ? .back : .front)
        let exercise = TrainingExerciseCatalogItem(
            id: "custom_\(makeID().uuidString)",
            name: cleanName,
            bodyPart: bodyPart,
            workoutCategory: "Custom",
            defaultSets: 3,
            defaultReps: "8-12",
            symbolName: "dumbbell.fill",
            secondaryMuscles: [],
            equipment: equipment,
            movementType: "Custom",
            trackingType: normalizedTrackingType(trackingType),
            defaultRestSeconds: 120,
            muscleProfile: ExerciseMuscleProfile(
                primary: selectedPrimary,
                secondary: selectedSecondary,
                orientation: orientation
            )
        )
        repository.addCustomTrainingExercise(exercise)
        return exercise
    }

    private func resetAccountScopedExercisesIfNeeded() {
        guard cachedUserID != repository.currentProfile.id else { return }
        cachedUserID = repository.currentProfile.id
        cachedExercises = nil
        cachedExercisesRevision = nil
        cachedSearchSignature = nil
        cachedSearchResults = nil
        cachedSearchSections = nil
        repository.clearCustomTrainingExercises()
    }

    private func overlapScore<T: Hashable>(_ lhs: [T], _ rhs: [T]) -> Double {
        let left = Set(lhs)
        let right = Set(rhs)
        guard !left.isEmpty || !right.isEmpty else { return 0 }
        let union = Double(left.union(right).count)
        return union == 0 ? 0 : Double(left.intersection(right).count) / union
    }

    private func trackingCompatibility(base: String, candidate: String) -> Double {
        let base = normalizedTrackingType(base)
        let candidate = normalizedTrackingType(candidate)
        if base == candidate { return 1.0 }
        if Set([base, candidate]) == Set(["Weight + Reps", "Bodyweight Reps"]) { return 0.55 }
        if Set([base, candidate]) == Set(["Bodyweight Reps", "Assisted Bodyweight"]) { return 0.70 }
        if base.contains("Time") && candidate.contains("Time") { return 0.75 }
        return 0.0
    }

    private func rankingCompatibility(base: String?, candidate: String?) -> Double {
        switch (base, candidate) {
        case let (lhs?, rhs?) where lhs == rhs:
            return 1.0
        case (nil, nil):
            return 0.5
        default:
            return 0.0
        }
    }

    private func normalizedTrackingType(_ value: String) -> String {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch clean.lowercased() {
        case "weight", "weighted", "weight and reps", "weight + reps":
            return "Weight + Reps"
        case "bodyweight", "bodyweight reps":
            return "Bodyweight Reps"
        case "reps only":
            return "Reps Only"
        case "assisted", "assisted bodyweight":
            return "Assisted Bodyweight"
        case "duration", "time":
            return "Time"
        case "weighted time", "weight + time":
            return "Weight + Time"
        default:
            return clean.isEmpty ? "Weight + Reps" : clean
        }
    }

    private func substitutionReasons(
        base: TrainingExerciseCatalogItem,
        candidate: TrainingExerciseCatalogItem,
        movementMatch: Bool,
        equipmentMatch: Bool,
        trackingMatch: Bool,
        rankingMatch: Bool
    ) -> [String] {
        var reasons: [String] = []
        let primaryOverlap = Set(base.resolvedMuscleProfile.primary)
            .intersection(candidate.resolvedMuscleProfile.primary)
        let secondaryOverlap = Set(base.resolvedMuscleProfile.secondary)
            .intersection(candidate.resolvedMuscleProfile.secondary)
        if !primaryOverlap.isEmpty { reasons.append("same primary muscles") }
        if movementMatch { reasons.append("same \(base.movementPattern.rawValue.lowercased()) pattern") }
        if equipmentMatch { reasons.append("Equipment: \(candidate.equipment)") }
        if trackingMatch { reasons.append("same logging method") }
        if rankingMatch { reasons.append("same ranking movement") }
        if !secondaryOverlap.isEmpty { reasons.append("similar assisting muscles") }
        if reasons.isEmpty && abs(base.difficulty.rawValue - candidate.difficulty.rawValue) <= 1 {
            reasons.append("similar difficulty")
        }
        return Array(reasons.prefix(3))
    }
}

private struct SearchSignature: Equatable {
    let query: String
    let filters: ExerciseLibraryFilterSelection?
    let excludingIDs: Set<String>
    let customExercisesRevision: Int
}
