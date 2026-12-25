import Foundation

enum MeasurementFormatting {
    static func workoutLoadText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }

    static func parseGroupedInteger(_ text: String) -> Int? {
        guard !text.isEmpty else { return nil }
        var digits = ""
        for character in text {
            if let digit = character.wholeNumberValue, (0...9).contains(digit) {
                digits.append(String(digit))
            } else if character == "," || character == "." || character == "'" || character == "’" || character == "٬"
                || character.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                continue
            } else {
                return nil
            }
        }
        return Int(digits)
    }

    static func parseLocalizedDecimal(_ text: String, locale: Locale = .current) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.isLenient = false
        return formatter.number(from: trimmed)?.doubleValue
    }

    static func localizedDecimalText(
        _ value: Double,
        locale: Locale = .current,
        minimumFractionDigits: Int = 0,
        maximumFractionDigits: Int = 15
    ) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = maximumFractionDigits
        formatter.minimumFractionDigits = minimumFractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func longClockText(_ totalSeconds: Int) -> String {
        let seconds = max(0, totalSeconds)
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    static func shortClockText(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        return shortClockText(seconds: seconds)
    }

    static func shortClockText(seconds totalSeconds: Int) -> String {
        let seconds = max(0, totalSeconds)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func signedShortClockText(_ duration: TimeInterval) -> String {
        return signedShortClockText(seconds: Int(duration.rounded()))
    }

    static func signedShortClockText(seconds deltaSeconds: Int) -> String {
        let sign = deltaSeconds >= 0 ? "+" : "-"
        let text = shortClockText(seconds: abs(deltaSeconds))
        return "\(sign)\(text)"
    }

    static func displayWeight(_ kilograms: Double, unit: UnitSystem) -> Double {
        convert(kilograms, from: .kilograms, to: unit)
    }

    static func convert(_ value: Double, from source: UnitSystem, to target: UnitSystem) -> Double {
        guard source != target else { return value }
        return target == .kilograms ? RankingCalculator.poundsToKilograms(value) : RankingCalculator.kilogramsToPounds(value)
    }

    static func normalizeToKilograms(_ value: Double, unit: UnitSystem) -> Double {
        convert(value, from: unit, to: .kilograms)
    }

    static func formatDisplayedWeight(_ kilograms: Double, unit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        "\(format(displayWeight(kilograms, unit: unit))) \(unit.shortLabel)"
    }

    static func formatRecordedWeight(_ value: Double, unit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        "\(format(value)) \(unit.shortLabel)"
    }

    static func displayRecordedVolume(_ value: Double, recordedUnit: UnitSystem, preferredUnit: UnitSystem) -> Double {
        convert(value, from: recordedUnit, to: preferredUnit)
    }

    static func formatRecordedVolume(
        _ value: Double,
        recordedUnit: UnitSystem,
        preferredUnit: UnitSystem,
        format: (Double) -> String = RankingCalculator.format
    ) -> String {
        "\(format(displayRecordedVolume(value, recordedUnit: recordedUnit, preferredUnit: preferredUnit))) \(preferredUnit.shortLabel) × reps"
    }

    static func compactDisplayedWeight(_ kilograms: Double, unit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        "\(format(displayWeight(kilograms, unit: unit)))\(unit.shortLabel)"
    }

    static func compactDisplayedWeightOrDash(_ kilograms: Double?, unit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        guard let kilograms else { return "—" }
        return compactDisplayedWeight(kilograms, unit: unit, format: format)
    }

    static func formatBodyweight(_ pounds: Double, preferredUnit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        let value = convert(pounds, from: .pounds, to: preferredUnit)
        return "\(format(value)) \(preferredUnit.shortLabel)"
    }

    static func displayBodyweightValue(_ pounds: Double, preferredUnit: UnitSystem) -> Double {
        convert(pounds, from: .pounds, to: preferredUnit)
    }

    static func formatBodyweightOrDash(_ pounds: Double?, preferredUnit: UnitSystem, format: (Double) -> String = RankingCalculator.format) -> String {
        guard let pounds, pounds > 0 else { return "—" }
        return formatBodyweight(pounds, preferredUnit: preferredUnit, format: format)
    }

    static func repetitionText(_ repetitions: Int, includeLabel: Bool = false) -> String {
        includeLabel ? "× \(repetitions) \(repetitions == 1 ? "rep" : "reps")" : "× \(repetitions)"
    }

    static func recordedLiftSetText(
        weight: Double,
        unit: UnitSystem,
        repetitions: Int,
        includeRepLabel: Bool = false,
        format: (Double) -> String = RankingCalculator.format
    ) -> String {
        let repLabel = includeRepLabel ? " \(repetitions == 1 ? "rep" : "reps")" : ""
        return "\(formatRecordedWeight(weight, unit: unit, format: format)) × \(repetitions)\(repLabel)"
    }

    static func recordedLiftSetTextWithX(
        weight: Double,
        unit: UnitSystem,
        repetitions: Int,
        includeRepLabel: Bool = false,
        format: (Double) -> String = RankingCalculator.format
    ) -> String {
        let repLabel = includeRepLabel ? " \(repetitions == 1 ? "rep" : "reps")" : ""
        return "\(formatRecordedWeight(weight, unit: unit, format: format)) x \(repetitions)\(repLabel)"
    }

    static func normalizedLiftSetText(
        weightKilograms: Double,
        preferredUnit: UnitSystem,
        repetitions: Int,
        includeRepLabel: Bool = false,
        format: (Double) -> String = RankingCalculator.format
    ) -> String {
        let repLabel = includeRepLabel ? " \(repetitions == 1 ? "rep" : "reps")" : ""
        return "\(formatDisplayedWeight(weightKilograms, unit: preferredUnit, format: format)) × \(repetitions)\(repLabel)"
    }

    static func workoutSetText(
        set: WorkoutSetLog,
        trackingKind: ExerciseTrackingKind,
        preferredUnit: UnitSystem? = nil,
        includeRepLabel: Bool = false,
        format: (Double) -> String = MeasurementFormatting.workoutLoadText
    ) -> String {
        let reps = set.reps ?? 0
        let unit = preferredUnit ?? set.recordedUnit
        let weight = convert(set.weight ?? 0, from: set.recordedUnit, to: unit)
        switch trackingKind {
        case .weightReps:
            let repLabel = includeRepLabel ? " \(reps == 1 ? "rep" : "reps")" : ""
            return "\(formatRecordedWeight(weight, unit: unit, format: format)) × \(reps)\(repLabel)"
        case .bodyweightReps, .repsOnly:
            return "\(reps) \(reps == 1 ? "rep" : "reps")"
        case .assistedBodyweight:
            return "\(reps) \(reps == 1 ? "rep" : "reps") @ \(formatRecordedWeight(weight, unit: unit, format: format)) assist"
        case .time:
            return shortClockText(TimeInterval(reps))
        case .weightTime:
            return "\(formatRecordedWeight(weight, unit: unit, format: format)) x \(shortClockText(TimeInterval(reps)))"
        }
    }

    static func bestPRsByReps(
        from points: [ExerciseProgressPoint]
    ) -> [(reps: Int, weight: Double, unit: UnitSystem)] {
        let grouped = Dictionary(grouping: points, by: \.reps)
        return grouped.compactMap { reps, values in
            guard let best = values.max(by: { lhs, rhs in
                let lhsKG = lhs.unit == .kilograms ? lhs.weight : RankingCalculator.poundsToKilograms(lhs.weight)
                let rhsKG = rhs.unit == .kilograms ? rhs.weight : RankingCalculator.poundsToKilograms(rhs.weight)
                return lhsKG < rhsKG
            }) else { return nil }
            return (reps, best.weight, best.unit)
        }
        .sorted { $0.reps < $1.reps }
    }

    static func formatWeight(_ kilograms: Double, format: (Double) -> String = RankingCalculator.format) -> String {
        format(kilograms)
    }

    static func shortDurationText(_ duration: TimeInterval) -> String {
        let minutes = max(0, Int(duration) / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func awardDisplay(for achievement: Achievement, unit: UnitSystem) -> Achievement {
        var display = achievement
        if achievement.title.contains("Verified Lift") {
            display.title = achievement.title.replacingOccurrences(of: "Verified", with: "Evidence-marked")
            display.description = "Counts submissions marked for video evidence, community verification, or competition verification. Review approval and ranking eligibility are tracked separately."
        } else if achievement.title == "First Lift Logged" || achievement.title.hasSuffix(" Lifts Logged") {
            display.title = achievement.title.replacingOccurrences(of: "Logged", with: "Submitted")
            display.description = "Record lift submissions. Public sharing and ranking approval are not required."
        } else if achievement.title == "1 Training Hours" {
            display.title = "1 Training Hour"
            display.description = "Accumulate 1 hour of training time."
        } else if achievement.title == "1 Programs Started" {
            display.title = "1 Program Started"
            display.description = "Start 1 structured training program."
        } else if let liftMilestone = liftAwardMilestone(for: achievement.title) {
            let formattedWeight = formattedAwardWeight(pounds: liftMilestone.pounds, unit: .pounds)
            display.title = "\(formattedWeight) \(liftMilestone.exercise)"
            display.description = "Log a \(liftMilestone.pounds.formatted()) lb \(liftMilestone.exercise.lowercased()) single in a completed working set or lift submission. Estimated 1RMs do not count."
        } else if let totalPounds = totalAwardPounds(for: achievement.title) {
            let formattedTotal = formattedAwardWeight(pounds: totalPounds, unit: .pounds)
            display.title = "\(formattedTotal) Total"
            display.description = "Build a \(totalPounds.formatted()) lb total from your best recorded bench, squat, and deadlift singles. Estimated 1RMs do not count."
        } else if let volumeKilograms = volumeAwardKilograms(for: achievement.title) {
            let formattedVolume = formattedAwardWeight(kilograms: volumeKilograms, unit: .kilograms)
            display.title = "\(formattedVolume) Lifted Volume"
            display.description = "Move \(volumeKilograms.formatted()) kg of lifted working-set volume."
        }
        if achievement.title.contains("Bodyweight"),
           ["Bench", "Squat", "Deadlift"].contains(where: achievement.title.contains) {
            display.description += " Use a recorded single from a completed working set or lift submission; estimated 1RMs do not count."
        }
        return display
    }

    static func awardWeightProgress(currentKilograms: Double, targetKilograms: Double, unit: UnitSystem) -> String {
        let progress = awardMetricProgress(
            current: convert(currentKilograms, from: .kilograms, to: unit),
            target: convert(targetKilograms, from: .kilograms, to: unit),
            unit: unit.shortLabel,
            remaining: targetKilograms - currentKilograms
                > 0 ? convert(targetKilograms - currentKilograms, from: .kilograms, to: unit) : 0
        )
        guard currentKilograms < targetKilograms else { return progress }
        let target = convert(targetKilograms, from: .kilograms, to: unit)
        let nearestInput = (target * 100).rounded() / 100
        let minimum = awardMinimumWeight(kilograms: targetKilograms, unit: unit)
        guard minimum > nearestInput else { return progress }
        let minimumLabel = minimum.formatted(.number.precision(.fractionLength(0...2)))
        return "\(progress) · Log at least \(minimumLabel) \(unit.shortLabel)"
    }

    static func awardMinimumWeight(kilograms: Double, unit: UnitSystem) -> Double {
        let converted = convert(kilograms, from: .kilograms, to: unit)
        var hundredths = (converted * 100).rounded()
        if normalizeToKilograms(hundredths / 100, unit: unit) < kilograms {
            hundredths += 1
        }
        return hundredths / 100
    }

    static func awardMetricProgress(current: Double, target: Double, unit: String, remaining: Double? = nil) -> String {
        func label(_ value: Double) -> String {
            "\(value.formatted(.number.precision(.fractionLength(0...2)))) \(unit)"
        }
        let currentLabel = label(current)
        let targetLabel = label(target)
        let progress = "\(currentLabel) / \(targetLabel)"
        let remaining = remaining ?? (target - current)
        guard remaining > 0, currentLabel == targetLabel else { return progress }
        let remainder = remaining < 0.01 ? "<\(label(0.01))" : label(remaining)
        return "\(progress) · \(remainder) remaining"
    }

    static func formattedAwardWeight(pounds: Double, unit: UnitSystem) -> String {
        formattedAwardWeight(kilograms: RankingCalculator.poundsToKilograms(pounds), unit: unit)
    }

    static func formattedAwardWeight(kilograms: Double, unit: UnitSystem) -> String {
        MeasurementFormatting.formatDisplayedWeight(kilograms, unit: unit) { value in
            Int(value.rounded()).formatted()
        }
    }

    static func liftAwardMilestone(for title: String) -> (pounds: Double, exercise: String)? {
        for exercise in ["Bench", "Squat", "Deadlift"] where title.hasSuffix(" \(exercise)") {
            let valueText = title.replacingOccurrences(of: " \(exercise)", with: "").replacingOccurrences(of: ",", with: "")
            guard let pounds = Double(valueText) else { return nil }
            return (pounds, exercise)
        }
        return nil
    }

    static func totalAwardPounds(for title: String) -> Double? {
        guard title.hasSuffix(" lb Total") else { return nil }
        let valueText = title
            .replacingOccurrences(of: " lb Total", with: "")
            .replacingOccurrences(of: ",", with: "")
        return Double(valueText)
    }

    static func volumeAwardKilograms(for title: String) -> Double? {
        let suffix = title.hasSuffix(" kg Lifted Volume")
            ? " kg Lifted Volume"
            : title.hasSuffix(" kg Volume") ? " kg Volume" : nil
        guard let suffix else { return nil }
        let valueText = title.replacingOccurrences(of: suffix, with: "")
            .replacingOccurrences(of: ",", with: "")
        return Double(valueText)
    }
}
