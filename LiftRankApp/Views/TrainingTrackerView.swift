import Charts
import PhotosUI
import SwiftData
import SwiftUI
import UserNotifications

struct TrainingTrackerView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @FocusState var isLibrarySearchFocused: Bool
    @State var segment: TrackerSegment
    @State var selectedWeekID: UUID?
    @State var selectedSessionForAdd: WorkoutSession?
    @State var selectedSessionToRun: WorkoutSession?
    @State var requestedWorkoutName = ""
    @State var workoutDateToLog = Date.now
    @State var showingWorkoutDatePicker = false
    @State var showingActiveWorkout = false
    @State var sessionToRepeat: WorkoutSession?
    @State var opensWorkoutAfterRepeat = false
    @State var showingWorkoutConflict = false
    @State var showingPlanSwitcher = false
    @State var showingCreatePlan = false
    @State var showingProgramImport = false
    @State var showingDeletePlan = false
    @State var planToDeleteID: UUID?
    @State var revealedPlanID: UUID?
    @State var showingRenamePlan = false
    @State var renamePlanName = ""
    @State var planDetailTab = "Weeks"
    @State var librarySearch = ""
    @State var libraryFilters = ExerciseLibraryFilterSelection()
    @State var showingLibraryFilters = false
    @State var selectedLibraryExercise: TrainingExerciseCatalogItem?
    @State var showingCreateLibraryExercise = false
    @State var selectedProgramTemplate: WorkoutProgramTemplate?
    @State var isProgramLibraryExpanded = false
    @State var programLibrarySearch = ""
    @State var programLibraryCategory = "All"
    @State var programLibraryDays = 0
    @State var programLibraryEquipment = "All"
    @State var showingProgressionEditor = false
    @State var showingScheduleEditor = false
    @State var selectedCompletedWorkout: CompletedWorkout?
    @State var focusedWorkoutSetID: UUID?
    @State var didOpenUITestFocusedWorkoutSet = false
    @State var workoutHistoryMonth = Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
    @State var selectedWorkoutHistoryDate: Date?
    @State var selectedProgressExerciseID: String?
    @State var progressSetupFilter: ExerciseHistorySetupFilter = .setup(.plateLoaded)
    @State var showingProgressExercisePicker = false
    @State var selectedProgressCategory: TrackerProgressCategory = .consistency
    @AppStorage("liftrank.progress.pinnedExercises") var storedPinnedProgressExercises = "{}"
    @State var progressOverviewDays = 30
    @State var showAllProgressComparisons = false
    @State var progressComparisonScope = "Period"
    @State var progressComparisonStart = Calendar.current.date(byAdding: .day, value: -90, to: .now) ?? .now
    @State var progressComparisonPlanID = ""
    @State var progressComparisonSessionName: String?
    @State var showingProgressPinPicker = false
    @AppStorage("liftrank.progress.exercise") var storedProgressExerciseID = ""
    @AppStorage("liftrank.rescheduleSuggestions.enabled") var rescheduleSuggestionsEnabled = true
    @State var rescheduleError: String?
    @State var movedWorkoutMessage: String?
    @State var strengthGoalTargetDraft = ""
    @State var strengthGoalExerciseID: String?
    @State var strengthGoalsRevision = 0
    @State var showingTrainingRecap = false
    @State var showingProgressExplanation = false
    @State var showingStrengthGoalEditor = false
    @State var savingStrengthGoal = false
    @State var strengthGoalError: String?
    @State var showAllMuscleSetRows = false
    @State var selectedBodyweightEntry: BodyweightEditorPresentation?
    @State var showAllMuscleVolumeRows = false
    @State var muscleWorkloadFilter: MuscleWorkloadFilter = .logged
    struct MuscleSelection: Identifiable, Hashable {
        let muscle: ExerciseMuscleRegion
        let weekStart: Date
        var id: Self { self }
    }

    @State var selectedProgressMuscle: MuscleSelection?
    @State var didOpenProgress = false
    @State var selectedExerciseWeightTrendDate: Date?
    @State var selectedExerciseStrengthTrendDate: Date?
    @State var selectedPlateauInsight: PlateauInsight?
    @State var selectedVolumeWeek: Date?
    @State var selectedStrengthTrendPeriod = "3M"
    @State var selectedBodyProgressPeriod = "1Y"
    @AppStorage("liftrank.dismissedPlateauInsights") var dismissedPlateauInsightIDs = ""
    let isEmbeddedInTab: Bool
    let isActiveTab: Bool

    init(startOnProgress: Bool = false, isEmbeddedInTab: Bool = false, isActiveTab: Bool = true) {
        _segment = State(initialValue: startOnProgress ? .progress : .today)
        self.isEmbeddedInTab = isEmbeddedInTab
        self.isActiveTab = isActiveTab
    }

    var body: some View { featureBody }
}
