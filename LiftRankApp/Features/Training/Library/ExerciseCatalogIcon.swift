import SwiftUI

struct ExerciseCatalogIcon: View {
    let exercise: TrainingExerciseCatalogItem

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: (id: String, image: UIImage)?

    var body: some View {
        Group {
            if let thumbnail, thumbnail.id == exercise.id {
                Image(uiImage: thumbnail.image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: exercise.symbolName)
                    .font(.title2)
                    .foregroundStyle(Color.liftAccentText)
            }
        }
        .frame(width: 54, height: 54)
        .background(Color.liftCardRaised)
        .clipShape(RoundedRectangle(cornerRadius: LiftDesign.controlRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .task(id: exercise.id) {
            guard thumbnail?.id != exercise.id,
                  let url = RepDBExerciseMedia.imageURLs(for: exercise.id).first,
                  let preview = await RepDBExerciseMedia.thumbnail(at: url, size: 54 * displayScale),
                  !Task.isCancelled else { return }
            thumbnail = (exercise.id, preview)
        }
    }

    private var accessibilityDescription: String {
        let profile = exercise.resolvedMuscleProfile
        let secondary = profile.secondary.isEmpty ? "" : "; assisting \(profile.secondaryDescription)"
        return "\(exercise.name); \(iconGroup.rawValue.lowercased()) exercise; primary muscles \(profile.primaryDescription)\(secondary)"
    }

    private enum IconGroup: String {
        case push = "PUSH"
        case pull = "PULL"
        case legs = "LEGS"
        case arms = "ARMS"
        case core = "CORE"
        case carry = "CARRY"
        case cardio = "CARDIO"
        case mobility = "MOBILITY"
        case strength = "STRENGTH"

        var symbol: String {
            switch self {
            case .push: return "arrow.up"
            case .pull: return "arrow.down"
            case .legs: return "figure.strengthtraining.functional"
            case .arms, .strength: return "dumbbell.fill"
            case .core: return "figure.core.training"
            case .carry: return "figure.walk"
            case .cardio: return "heart.fill"
            case .mobility: return "figure.flexibility"
            }
        }
    }

    private var iconGroup: IconGroup {
        let category = exercise.workoutCategory.lowercased()
        if category == "cardio" { return .cardio }
        if category == "mobility" { return .mobility }
        if category == "carry" || exercise.movementPattern == .carry { return .carry }
        if category == "core" { return .core }
        if category == "arms" { return .arms }
        if category == "push" { return .push }
        if category == "pull" { return .pull }
        if category == "legs" || category == "pull/legs" { return .legs }
        if category == "conditioning" { return .cardio }

        switch exercise.movementPattern {
        case .horizontalPress, .verticalPress: return .push
        case .horizontalPull, .verticalPull: return .pull
        case .squat, .hinge, .lunge, .calf: return .legs
        case .curl, .elbowExtension: return .arms
        case .shoulderIsolation: return .push
        case .core: return .core
        case .carry: return .carry
        case .other: break
        }

        let bodyPart = exercise.bodyPart.lowercased()
        if bodyPart.contains("core") || bodyPart.contains("oblique") { return .core }
        if bodyPart.contains("quad") || bodyPart.contains("hamstring") || bodyPart.contains("glute") || bodyPart.contains("calf") { return .legs }
        if bodyPart.contains("bicep") || bodyPart.contains("tricep") || bodyPart.contains("forearm") { return .arms }
        if bodyPart.contains("chest") || bodyPart.contains("shoulder") { return .push }
        if bodyPart.contains("back") || bodyPart.contains("lat") { return .pull }
        return .strength
    }

    private var iconSymbol: String {
        switch exercise.movementPattern {
        case .horizontalPress: "figure.strengthtraining.traditional"
        case .verticalPress: "figure.stand"
        case .horizontalPull: "figure.rower"
        case .verticalPull: "figure.climbing"
        case .squat, .hinge, .lunge, .calf: "figure.strengthtraining.functional"
        case .curl, .elbowExtension, .shoulderIsolation: "figure.arms.open"
        case .core: "figure.core.training"
        case .carry: "figure.walk"
        case .other: iconGroup.symbol
        }
    }
}

enum RepDBExerciseMedia {
    static let attribution = "Exercise data by RepDB (repdb.co)"

    nonisolated static func thumbnail(at url: URL, size: CGFloat) async -> UIImage? {
        guard !Task.isCancelled, let image = UIImage(contentsOfFile: url.path) else { return nil }
        return await image.byPreparingThumbnail(ofSize: CGSize(width: size, height: size))
    }

    static func imageURLs(for exerciseID: String) -> [URL] {
        let folder = Bundle.main.bundleURL.appendingPathComponent("ExerciseGuides")
        return (MockData.exerciseGuideFrames[exerciseID] ?? []).map { folder.appendingPathComponent($0) }
    }
}

struct ExerciseNameIcon: View {
    let name: String
    let fallbackSymbol: String

    private var resolvedFallbackSymbol: String {
        let weakSymbols = [
            "dumbbell.fill",
            "arrow.up",
            "arrow.down",
            "arrow.left.and.right",
            "figure.arms.open",
            "figure.strengthtraining.traditional"
        ]
        return weakSymbols.contains(fallbackSymbol)
            ? "figure.strengthtraining.functional"
            : fallbackSymbol
    }

    private var catalogExercise: TrainingExerciseCatalogItem? {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return MockData.trainingExerciseLibrary.first { exercise in
            exercise.name.lowercased() == normalizedName ||
            exercise.searchAliases.contains { $0.lowercased() == normalizedName }
        }
    }

    var body: some View {
        if let catalogExercise {
            ExerciseCatalogIcon(exercise: catalogExercise)
                .scaleEffect(0.72)
        } else {
            Image(systemName: resolvedFallbackSymbol)
                .foregroundStyle(Color.liftAccentText)
        }
    }
}
