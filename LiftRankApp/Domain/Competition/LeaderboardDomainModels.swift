import Foundation

enum RankingType: String, Codable, CaseIterable, Identifiable {
    case absolute = "Absolute"
    case poundForPound = "Pound-for-pound"
    case total = "Total"
    case relativeTotal = "Relative total"
    case mostImproved = "Most improved"
    var id: String { rawValue }
}

struct RivalSeason {
    enum Track: String, CaseIterable, Decodable {
        case improvement, consistency
        var title: String { self == .improvement ? "Improvement" : "Consistency" }
    }

    struct Standing: Identifiable {
        let id: UUID
        let name: String
        let rank: Int
        let score: Double
        let movement: CompetitiveMovement?
    }

    let startsAt: Date
    let endsAt: Date
    let asOf: Date
    let results: [Track: [Standing]]

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    var daysRemaining: Int {
        Self.calendar.dateComponents([.day], from: Self.calendar.startOfDay(for: asOf), to: endsAt).day ?? 0
    }

    func nextRival(for viewer: UUID, track: Track) -> Standing? {
        guard let rows = results[track], let own = rows.first(where: { $0.id == viewer }) else { return nil }
        return rows.last { $0.rank < own.rank && $0.score > own.score }
    }
}

struct LeaderboardEntry: Identifiable, Hashable {
    var id: UUID { lift.id }
    let rank: Int
    let profile: UserProfile
    let lift: LiftSubmission
    let rankMovement: Int
    let score: Double
    let powerliftingBreakdown: PowerliftingBreakdown?
}

struct PowerliftingBreakdown: Hashable {
    var squatKilograms: Double?
    var benchKilograms: Double?
    var deadliftKilograms: Double?

    var totalKilograms: Double {
        (squatKilograms ?? 0) + (benchKilograms ?? 0) + (deadliftKilograms ?? 0)
    }
}

struct LeaderboardFilters: Hashable {
    var exerciseID: String?
    var rankingType: RankingType = .total
    var repetitionCount: Int?
    var sexCategory: SexCategory?
    var ageGroup: String?
    var weightClassID: String?
    var experienceLevel: ExperienceLevel?
    var gymID: UUID?
    var cityID: UUID?
    var city: String?
    var state: String?
    var country: String?
    var verificationLevel: VerificationStatus?
    var timeRange: String = "All time"
}

struct Achievement: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var description: String
    var symbolName: String
}

struct CompetitiveStatistics: Codable, Hashable {
    var totalWorkouts: Int = 0
    var lifetimeWorkingSetVolume: Double = 0
    var totalActiveTrainingTime: TimeInterval = 0
    var totalWorkingSetRepetitions: Int = 0
    var prCount: Int = 0
    var currentStreak: Int = 0
    var longestStreak: Int = 0
    var verifiedLiftCount: Int = 0
    var currentGlobalTotalRank: Int?
    var highestGlobalTotalRank: Int?
    var currentGymTotalRank: Int?
    var highestGymTotalRank: Int?
    var daysAtNumberOne: Int = 0
    var weeksAtNumberOne: Int = 0
    var biggestRealDailyRankingJump: Int = 0
    var topTenDailyFinishes: Int = 0
    var topHundredDailyFinishes: Int = 0
}

struct AchievementUnlock: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let unlockedAt: Date
}

struct RankingHistorySnapshot: Identifiable, Codable, Hashable {
    let id: UUID
    let capturedAt: Date
    let globalTotalRank: Int?
    let gymTotalRank: Int?
}

struct RivalLiftComparison: Identifiable {
    var id: UUID { ownLift.id }
    let ownLift: LiftSubmission
    let rivalLift: LiftSubmission

    static func exerciseKey(_ id: String) -> String {
        CompetitiveMovement.resolve(exerciseID: id)?.canonicalExerciseID ?? id
    }

    static func oneRepMaxKilograms(_ lift: LiftSubmission) -> Double {
        RankingCalculator.epleyOneRepMax(weight: lift.normalizedWeightKilograms, repetitions: lift.repetitions)
    }

    var differenceKilograms: Double {
        Self.oneRepMaxKilograms(ownLift) - Self.oneRepMaxKilograms(rivalLift)
    }
}

/// Scores only the shared setups selected for this comparison, in canonical kilograms.
struct LiftMatchup {
    struct Row: Identifiable {
        let comparison: RivalLiftComparison
        let first: Double
        let second: Double
        var id: UUID { comparison.id }
        var maximum: Double { max(first, second) }
        var difference: Double { abs(first - second) < 0.000001 ? 0 : first - second }
    }

    let rows: [Row]
    let firstTotal: Double
    let secondTotal: Double
    let firstWins: Int
    let secondWins: Int
    var ties: Int { rows.count - firstWins - secondWins }
    var firstShare: Double { rows.isEmpty ? 0 : firstTotal / (firstTotal + secondTotal) }
    var difference: Double { abs(firstTotal - secondTotal) < 0.000001 ? 0 : firstTotal - secondTotal }

    init(_ matches: [RivalLiftComparison], estimated: Bool, viewerIsFirst: Bool) {
        func score(_ lift: LiftSubmission) -> Double {
            estimated ? RivalLiftComparison.oneRepMaxKilograms(lift) : lift.normalizedWeightKilograms
        }
        rows = matches.compactMap { match in
            let own = score(match.ownLift)
            let rival = score(match.rivalLift)
            guard own.isFinite, rival.isFinite, own > 0, rival > 0 else { return nil }
            return Row(comparison: match, first: viewerIsFirst ? own : rival, second: viewerIsFirst ? rival : own)
        }
        firstTotal = rows.reduce(0) { $0 + $1.first }
        secondTotal = rows.reduce(0) { $0 + $1.second }
        firstWins = rows.filter { $0.difference > 0 }.count
        secondWins = rows.filter { $0.difference < 0 }.count
    }
}

/// Suggested groupings only; exercise identity and setup still control matching.
enum LiftComparisonGroup: String, CaseIterable, Identifiable {
    case sbd, bench, squat, deadlift, overheadPress
    case all, upperPush, upperPull, lowerBody, chest, back, shoulders, arms

    static let bookmarkGroups: [Self] = [.sbd, .bench, .squat, .deadlift, .overheadPress]
    static let shortcuts: [Self] = [.sbd, .all, .upperPush, .upperPull, .lowerBody, .chest, .back, .shoulders, .arms,
                                    .bench, .squat, .deadlift, .overheadPress]
    var canBookmark: Bool { Self.bookmarkGroups.contains(self) }
    var shortTitle: String { self == .sbd ? "Big 3" : title }

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sbd: "Squat, bench and deadlift"
        case .bench: "Bench press"
        case .squat: "Squat"
        case .deadlift: "Deadlift"
        case .overheadPress: "Overhead press"
        case .all: "All shared"
        case .upperPush: "Upper push"
        case .upperPull: "Upper pull"
        case .lowerBody: "Lower body"
        case .chest: "Chest"
        case .back: "Back"
        case .shoulders: "Shoulders"
        case .arms: "Arms"
        }
    }
    var movements: [CompetitiveMovement] {
        switch self {
        case .sbd: [.backSquat, .barbellBenchPress, .conventionalDeadlift, .sumoDeadlift]
        case .bench: [.barbellBenchPress]
        case .squat: [.backSquat]
        case .deadlift: [.conventionalDeadlift, .sumoDeadlift]
        case .overheadPress, .shoulders: [.standingBarbellOverheadPress]
        case .upperPush: [.barbellBenchPress, .standingBarbellOverheadPress, .dumbbellBenchPress]
        case .upperPull, .back: [.bentOverBarbellRow]
        case .lowerBody: [.backSquat, .conventionalDeadlift, .sumoDeadlift]
        case .chest: [.barbellBenchPress, .dumbbellBenchPress]
        case .arms, .all: []
        }
    }
    var suggestedAccessories: [String] {
        switch self {
        case .sbd, .all, .upperPush, .upperPull, .lowerBody, .chest, .back, .shoulders, .arms: []
        case .bench: ["incline_db_press", "bb_close_grip_bench", "triceps_pressdown", "barbell_row"]
        case .squat: ["leg_press", "db_split_squat", "leg_extension", "seated_leg_curl"]
        case .deadlift: ["romanian_deadlift", "hip_thrust", "seated_leg_curl", "barbell_row"]
        case .overheadPress: ["db_seated_press", "cable_lateral_raise", "overhead_triceps_extension"]
        }
    }
    func matches(_ lift: LiftSubmission, bodyPart: String?) -> Bool {
        if self == .all || containsMainLift(lift) { return true }
        guard let part = bodyPart?.lowercased() else { return false }
        let regions: [String]
        switch self {
        case .upperPush: regions = ["chest", "shoulders", "triceps"]
        case .upperPull: regions = ["back", "lats", "rear delts", "traps", "biceps"]
        case .lowerBody: regions = ["quads", "quadriceps", "glutes", "hamstrings", "legs", "calves", "adductors", "hips", "tibialis"]
        case .chest: regions = ["chest"]
        case .back: regions = ["back", "lats", "traps"]
        case .shoulders: regions = ["shoulders", "rear delts", "rotator cuff"]
        case .arms: regions = ["biceps", "triceps", "forearms"]
        default: return false
        }
        return regions.contains { part.contains($0) }
    }

    func containsMainLift(_ lift: LiftSubmission) -> Bool {
        guard let movement = lift.competitiveMovement ?? CompetitiveMovement.resolve(exerciseID: lift.exerciseID) else { return false }
        return movements.contains(movement)
    }
}

struct CompeteStanding: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rank: Int
    let totalKilograms: Double

    static func nearby(in standings: [Self], viewerID: UUID, excluding excluded: Set<UUID>) -> [Self] {
        var seen: Set<UUID> = []
        let visible = standings.sorted { $0.rank < $1.rank }.filter {
            $0.rank > 0 && $0.totalKilograms.isFinite && $0.totalKilograms > 0
                && ($0.id == viewerID || !excluded.contains($0.id)) && seen.insert($0.id).inserted
        }
        guard let index = visible.firstIndex(where: { $0.id == viewerID }) else { return [] }
        return Array(visible[max(0, index - 1)..<min(visible.count, index + 2)])
    }

    func gapText(from viewer: Self, unit: UnitSystem) -> String {
        let gap = MeasurementFormatting.displayWeight(totalKilograms - viewer.totalKilograms, unit: unit)
        if abs(gap) < 0.000_001 { return "Tied with you" }
        let magnitude = abs(gap) < 0.05 ? "Less than 0.1" : abs(gap).formatted(.number.precision(.fractionLength(0...1)))
        return "\(magnitude) \(unit.shortLabel) \(gap > 0 ? "ahead" : "behind")"
    }
}

struct CompeteAthlete: Identifiable {
    let id: UUID
    let name: String
    var handle: String? = nil

    static func choices(_ candidates: [Self], excluding excluded: Set<UUID>) -> [Self] {
        var seen = excluded
        return candidates.filter { seen.insert($0.id).inserted }
    }
}

struct RivalComparisonRecord: Decodable, Identifiable {
    enum Kind: String, Decodable {
        case weightReps, bodyweightReps, repsOnly, time, assistedBodyweight, weightTime

        var usesWeight: Bool { self == .weightReps || self == .assistedBodyweight || self == .weightTime }
        var isTimed: Bool { self == .time || self == .weightTime }
    }

    let id: UUID
    let userID: UUID
    let exerciseID: String
    let exerciseName: String
    let kind: Kind
    let kilograms: Double?
    let reps: Int
    let equipment: EquipmentType
    let variation: String
    let perHand: Bool
    let performedAt: Date
    let source: String
    let publishedProfile: Bool
    let comparisonSetup: String?

    enum CodingKeys: String, CodingKey {
        case id, kilograms, reps, equipment, variation, source
        case userID = "user_id", exerciseID = "exercise_id", exerciseName = "exercise_name"
        case kind = "tracking_kind", perHand = "per_hand", performedAt = "performed_at"
        case publishedProfile = "published_profile", comparisonSetup = "comparison_setup"
    }

    var isWorkoutSet: Bool { source == "Shared workout set" }

    func isValid(for participants: Set<UUID>, viewerID: UUID) -> Bool {
        guard participants.contains(userID), reps > 0,
              ![exerciseID, exerciseName, variation].contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              !variation.hasSuffix(" · Load type unrecorded") || userID == viewerID && comparisonSetup == nil else { return false }
        if kind.usesWeight {
            guard let kilograms, kilograms.isFinite, kilograms >= 0,
                  RankingCalculator.kilogramsToPounds(kilograms).isFinite,
                  kind != .weightReps || kilograms > 0,
                  kind != .weightReps || reps > 10 ||
                    RankingCalculator.kilogramsToPounds(RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps)).isFinite
            else { return false }
        } else if kilograms != nil { return false }
        if !isWorkoutSet {
            return source == "Public lift submission" && !publishedProfile && kind == .weightReps && reps <= 10 && comparisonSetup == nil
        }
        if let comparisonSetup, comparisonSetup.range(of: #"^w[1-9][0-9]*$"#, options: .regularExpression) == nil { return false }
        if publishedProfile {
            return userID != viewerID && equipment == .raw && variation == "Published workout set" && !perHand
                && exerciseID.range(of: #"^[a-z0-9]+(?:_[a-z0-9]+)*$"#, options: .regularExpression) != nil
        }
        return userID == viewerID || kind == .weightReps && reps <= 10
    }

    func score(estimated: Bool) -> Double? {
        guard kind == .weightReps else { return Double(reps) }
        guard let kilograms else { return nil }
        if !estimated { return kilograms }
        return reps <= 10 ? RankingCalculator.epleyOneRepMax(weight: kilograms, repetitions: reps) : nil
    }
}

struct RivalComparisonExercise: Identifiable {
    let id: String
    let name: String
    let first: RivalComparisonRecord?
    let second: RivalComparisonRecord?
    let compatible: Bool
    let winner: Int?

    static func rows(
        records: [RivalComparisonRecord], firstID: UUID, secondID: UUID,
        catalog: [TrainingExerciseCatalogItem], estimated: Bool
    ) -> [Self] {
        func key(_ exerciseID: String) -> String {
            RivalLiftComparison.exerciseKey(exerciseID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                .replacingOccurrences(of: "-", with: "_")
        }
        var names: [String: String] = [:]
        var slugIDs: [String: Set<String>] = [:]
        for exercise in catalog {
            let id = key(exercise.id)
            names[id] = exercise.name
            let slug = exercise.name.lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            slugIDs[key(slug), default: []].insert(id)
        }
        func publishedID(_ record: RivalComparisonRecord) -> String {
            let id = key(record.exerciseID)
            if names[id] != nil { return id }
            if let matches = slugIDs[id], matches.count == 1, let match = matches.first { return match }
            return id
        }

        let attestations = Dictionary(grouping: records.filter { $0.comparisonSetup != nil }, by: { $0.comparisonSetup ?? "" })
            .compactMapValues { rows -> String? in
                let known = Set(rows.filter { !$0.publishedProfile }.map { key($0.exerciseID) })
                guard known.count <= 1 else { return nil }
                return known.first ?? Set(rows.map(publishedID)).sorted {
                    let leftKnown = names[$0] != nil
                    let rightKnown = names[$1] != nil
                    return leftKnown == rightKnown ? $0 < $1 : leftKnown
                }.first
            }
        let groups = Dictionary(grouping: records) { row in
            row.publishedProfile ? row.comparisonSetup.flatMap { attestations[$0] } ?? publishedID(row) : key(row.exerciseID)
        }
        func setupKey(_ row: RivalComparisonRecord) -> String {
            if let token = row.comparisonSetup, attestations[token] != nil {
                return "workout:\(row.kind.rawValue):\(token)"
            }
            // Without a shared setup attestation, workout records are only displayable for their owner.
            let owner = row.isWorkoutSet ? row.userID.uuidString : ""
            return [row.source, row.kind.rawValue, row.equipment.rawValue,
                    row.variation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    String(row.perHand), owner].joined(separator: "|")
        }
        func isNewer(_ lhs: RivalComparisonRecord, than rhs: RivalComparisonRecord) -> Bool {
            lhs.performedAt == rhs.performedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.performedAt > rhs.performedAt
        }
        func best(_ rows: [RivalComparisonRecord]) -> RivalComparisonRecord? {
            rows.max { first, second in
                let firstValue = first.score(estimated: estimated) ?? 0
                let secondValue = second.score(estimated: estimated) ?? 0
                return firstValue == secondValue ? isNewer(second, than: first) : firstValue < secondValue
            }
        }

        return groups.compactMap { id, group -> Self? in
            let eligible = group.filter { $0.score(estimated: estimated) != nil }
            var common: (first: RivalComparisonRecord, second: RivalComparisonRecord, date: Date)?
            var first: RivalComparisonRecord?
            var second: RivalComparisonRecord?
            for (_, rows) in Dictionary(grouping: eligible, by: setupKey).sorted(by: { $0.key < $1.key }) {
                let left = rows.filter { $0.userID == firstID }
                let right = rows.filter { $0.userID == secondID }
                let bestLeft = best(left)
                let bestRight = best(right)
                if let bestLeft, first.map({ isNewer(bestLeft, than: $0) }) ?? true { first = bestLeft }
                if let bestRight, second.map({ isNewer(bestRight, than: $0) }) ?? true { second = bestRight }
                if let bestLeft, let bestRight,
                   let newestLeft = left.map(\.performedAt).max(), let newestRight = right.map(\.performedAt).max() {
                    let sharedDate = min(newestLeft, newestRight)
                    if common.map({ sharedDate > $0.date }) ?? true { common = (bestLeft, bestRight, sharedDate) }
                }
            }
            guard let name = names[id] ?? group.first?.exerciseName else { return nil }
            var winner: Int?
            if let common, let left = common.first.score(estimated: estimated), let right = common.second.score(estimated: estimated) {
                if abs(left - right) > 8 * Double.ulpOfOne * max(left, right, 1) { winner = left > right ? 0 : 1 }
            }
            return .init(id: id, name: name, first: common?.first ?? first, second: common?.second ?? second,
                         compatible: common != nil, winner: winner)
        }.sorted {
            let bigLifts = ["back_squat", "barbell_bench_press", "conventional_deadlift"]
            let left = bigLifts.firstIndex(of: $0.id) ?? bigLifts.count
            let right = bigLifts.firstIndex(of: $1.id) ?? bigLifts.count
            if left != right { return left < right }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

struct SavedComparisonSettings: Codable, Equatable, Hashable {
    var start: String?
    var through: String?
    let unit: String
    let metric: String
    let group: String
    let supporting: String
    let viewerSlot: String

    enum CodingKeys: String, CodingKey {
        case start, through, unit, metric, group, supporting
        case viewerSlot = "viewer_slot"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(start, forKey: .start)
        try container.encode(through, forKey: .through)
        try container.encode(unit, forKey: .unit)
        try container.encode(metric, forKey: .metric)
        try container.encode(group, forKey: .group)
        try container.encode(supporting, forKey: .supporting)
        try container.encode(viewerSlot, forKey: .viewerSlot)
    }

    var isValid: Bool {
        (start == nil || Self.parseDay(start) != nil) && (through == nil || Self.parseDay(through) != nil)
            && (start == nil || through == nil || (start ?? "") <= (through ?? ""))
            && through != "9999-12-31"
            && ["kg", "lb"].contains(unit) && ["recorded", "estimated"].contains(metric)
            && LiftComparisonGroup(rawValue: group)?.canBookmark == true
            && ["all", "shared"].contains(supporting) && ["left", "right"].contains(viewerSlot)
    }

    var rangeStartUTC: Date? { Self.parseDay(start) }
    var rangeEndUTC: Date? { Self.parseDay(through)?.addingTimeInterval(86_400) }

    func includes(_ date: Date) -> Bool {
        (rangeStartUTC.map { date >= $0 } ?? true) && (rangeEndUTC.map { date < $0 } ?? true)
    }

    private static func parseDay(_ value: String?) -> Date? {
        guard let value, value.range(of: #"^[1-9][0-9]{3}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = .gmt
        parser.dateFormat = "yyyy-MM-dd"
        guard let parsed = parser.date(from: value), parser.string(from: parsed) == value else { return nil }
        return parsed
    }
}

struct SavedComparison: Codable, Identifiable {
    let id: UUID
    let settings: SavedComparisonSettings
    enum CodingKeys: String, CodingKey {
        case id = "target_athlete_id", settings
    }
}

struct SavedComparisonPage: Decodable {
    let revision: String
    let items: [SavedComparison]
    let nextTargetID: UUID?

    enum CodingKeys: String, CodingKey {
        case revision, items
        case nextTargetID = "next_target_id"
    }
}

struct SavedComparisonBookmark: Decodable {
    let revision: String
    let bookmark: SavedComparison?
}
