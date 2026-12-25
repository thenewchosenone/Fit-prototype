import SwiftUI

struct ActiveWorkoutAddExercisePickerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var selectedBodyPart = "All"
    @State private var selectedEquipment = "All"
    @State private var selectedIDs: [String] = []
    @State private var descriptionExercise: TrainingExerciseCatalogItem?
    @State private var showingCreateExercise = false

    private let bodyPartFilters = ["All", "Chest", "Back", "Shoulders", "Arms", "Legs", "Glutes", "Core"]

    private var existingIDs: Set<String> {
        Set(appState.activeWorkout?.exercises.map(\.exerciseID) ?? [])
    }

    private var equipmentFilters: [String] {
        ["All"] + Array(Set(appState.exerciseLibraryStore.pickerExercises.map(\.equipmentGroup))).sorted()
    }

    private var results: [ExerciseSearchResult] {
        let options = appState.exerciseLibraryStore.pickerExercises
            .filter { selectedBodyPart == "All" || matchesBodyPart($0, filter: selectedBodyPart) }
            .filter { selectedEquipment == "All" || $0.equipmentGroup == selectedEquipment }
        return ExerciseCatalogSearch.searchPicker(exercises: options, query: searchText, picker: .workout)
    }

    var body: some View {
        let results = results
        let existingIDs = existingIDs
        return NavigationStack {
            AppBackground {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        searchField
                        filterBar
                        createExerciseButton
                        Text("\(results.count) \(results.count == 1 ? "exercise" : "exercises")")
                            .font(.caption)
                            .foregroundStyle(Color.liftMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("workout.addExercise.matchCount")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if results.isEmpty {
                                VStack(spacing: 12) {
                                    LiftEmptyState(
                                        title: "No exercises found",
                                        message: "Try another search or clear the active filters.",
                                        symbolName: "magnifyingglass"
                                    )
                                    Button("Clear search and filters") {
                                        searchText = ""
                                        selectedBodyPart = "All"
                                        selectedEquipment = "All"
                                    }
                                    .buttonStyle(LiftSecondaryButtonStyle())
                                }
                                .padding(.vertical, 32)
                            }
                            ForEach(results) { result in
                                let exercise = result.exercise
                                let isExisting = existingIDs.contains(exercise.id)
                                let isSelected = selectedIDs.contains(exercise.id)
                                HStack(spacing: 12) {
                                    ExerciseCatalogIcon(exercise: exercise).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(exercise.name)
                                            .font(LiftTypography.rowEmphasis)
                                            .foregroundStyle(Color.liftText)
                                        if let reason = result.reasonLabel {
                                            Text(reason)
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(Color.liftAccentText)
                                        }
                                        Text("\(exercise.bodyPart) • \(exercise.equipment) • \(exercise.defaultSets) × \(exercise.defaultReps)")
                                            .font(.caption)
                                            .foregroundStyle(Color.liftMuted)
                                    }
                                    Spacer()
                                    Image(systemName: isExisting || isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(LiftTypography.sectionTitle)
                                        .foregroundStyle(isExisting ? Color.liftGreen : isSelected ? Color.liftAccentText : Color.liftMuted)
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard !isExisting else { return }
                                    if isSelected { selectedIDs.removeAll { $0 == exercise.id } }
                                    else { selectedIDs.append(exercise.id) }
                                }
                                .onLongPressGesture(minimumDuration: 0.45) {
                                    descriptionExercise = exercise
                                    Haptics.light()
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityLabel(isExisting ? "\(exercise.name), already in workout" : isSelected ? "\(exercise.name), selected" : exercise.name)

                                Divider().overlay(Color.liftOverlay)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 100)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("Add Exercises")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selectedIDs.isEmpty ? "Add" : "Add \(selectedIDs.count)") {
                        let selected = selectedIDs.compactMap { appState.exerciseLibraryStore.exerciseForSelection(id: $0) }
                        appState.addExercisesToActiveWorkout(selected)
                        dismiss()
                    }
                    .disabled(selectedIDs.isEmpty)
                }
            }
            .alert(item: $descriptionExercise) { exercise in
                Alert(
                    title: Text(exercise.name),
                    message: Text(exerciseDescription(for: exercise)),
                    dismissButton: .default(Text("Done"))
                )
            }
            .sheet(isPresented: $showingCreateExercise) {
                LibraryCustomExerciseView { exercise in
                    appState.addExercisesToActiveWorkout([exercise])
                    dismiss()
                }
                .environmentObject(appState)
                .presentationDetents([.large])
            }
        }
    }

    private var createExerciseButton: some View {
        Button {
            showingCreateExercise = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill")
                    .font(.headline)
                Text("Create custom exercise")
                    .font(.subheadline)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(LiftTypography.compactEmphasis)
            }
            .foregroundStyle(Color.liftMuted)
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.liftCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workout.addExercise.createCustom")
    }

    private func exerciseDescription(for exercise: TrainingExerciseCatalogItem) -> String {
        guard let guidance = exercise.guidance else {
            return "\(exercise.bodyPart) exercise using \(exercise.equipment)."
        }

        if guidance.cues.isEmpty {
            return guidance.summary
        }

        return "\(guidance.summary)\n\nCues: \(guidance.cues.joined(separator: " • "))"
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.liftAccentText)
            TextField("Search exercises", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.liftAccentText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(minHeight: 46)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bodyPartFilters, id: \.self) { filter in
                    filterChip(filter, isSelected: selectedBodyPart == filter) {
                        selectedBodyPart = filter
                    }
                }

                Menu {
                    ForEach(equipmentFilters, id: \.self) { equipment in
                        Button(equipment) { selectedEquipment = equipment }
                    }
                } label: {
                    Label(selectedEquipment == "All" ? "Equipment" : selectedEquipment, systemImage: "slider.horizontal.3")
                        .font(LiftTypography.compactEmphasis)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(selectedEquipment == "All" ? Color.liftCard : Color.liftBlue.opacity(0.18))
                        .foregroundStyle(selectedEquipment == "All" ? Color.liftMuted : Color.liftAccentText)
                        .clipShape(Capsule())
                }
            }
        }
    }

    private func filterChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LiftTypography.compactEmphasis)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(isSelected ? Color.liftBlue : Color.liftCard)
                .foregroundStyle(isSelected ? Color.liftOnAccent : Color.liftMuted)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func matchesBodyPart(_ exercise: TrainingExerciseCatalogItem, filter: String) -> Bool {
        let bodyPart = exercise.bodyPart.lowercased()
        switch filter {
        case "Back":
            return bodyPart.contains("back") || bodyPart.contains("lat") || bodyPart.contains("trap")
        case "Shoulders":
            return bodyPart.contains("shoulder") || bodyPart.contains("delt") || bodyPart.contains("rotator")
        case "Arms":
            return bodyPart.contains("bicep") || bodyPart.contains("tricep") || bodyPart.contains("arm") || bodyPart.contains("forearm")
        case "Legs":
            return bodyPart.contains("quad") || bodyPart.contains("hamstring") || bodyPart.contains("leg") || bodyPart.contains("calf") || bodyPart.contains("adductor") || bodyPart.contains("tibialis")
        case "Core":
            return bodyPart.contains("core") || bodyPart.contains("oblique")
        default:
            return bodyPart.contains(filter.lowercased())
        }
    }
}
