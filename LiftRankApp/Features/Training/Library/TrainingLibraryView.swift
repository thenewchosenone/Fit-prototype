import SwiftUI

extension TrainingTrackerView {
    @ViewBuilder
    func libraryAlphabetIndex(
        scrollProxy: ScrollViewProxy,
        sections: [ExerciseLibrarySection]
    ) -> some View {
        if sections.count > 1 {
            ExerciseLibraryAlphabetIndex(letters: sections.map(\.letter)) { letter in
                scrollProxy.scrollTo("library-letter-\(letter)", anchor: .top)
            }
        }
    }

    private func libraryRow(_ result: ExerciseSearchResult) -> some View {
        let exercise = result.exercise
        return Button {
            selectedLibraryExercise = exercise
        } label: {
            HStack(spacing: 12) {
                ExerciseCatalogIcon(exercise: exercise).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(exercise.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.liftText)
                    if let reason = result.reasonLabel, !librarySearch.isEmpty {
                        Text(reason)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.liftAccentText)
                    }
                    Text("\(exercise.equipment) • \(exercise.resolvedMuscleProfile.primaryDescription)")
                        .font(.caption)
                        .foregroundStyle(Color.liftMuted)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(LiftTypography.compactEmphasis)
                    .foregroundStyle(Color.liftAccentText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens exercise details, history, records, and charts")
    }

    func library(
        scrollProxy: ScrollViewProxy,
        results: [ExerciseSearchResult],
        sections: [ExerciseLibrarySection]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    librarySearchField
                    libraryFilterButton(expanded: true)
                    libraryCreateButton(expanded: true)
                    if librarySearch.isEmpty && sections.count > 1 {
                        Menu {
                            ForEach(sections.map(\.letter), id: \.self) { letter in
                                Button(letter) {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                        scrollProxy.scrollTo("library-letter-\(letter)", anchor: .top)
                                    }
                                }
                            }
                        } label: {
                            Label("Jump to letter", systemImage: "textformat.abc")
                                .frame(minHeight: LiftDesign.minimumTouchTarget)
                        }
                        .accessibilityIdentifier("library.chooseLetter")
                    }
                }
            } else {
                HStack(spacing: 0) {
                    librarySearchField
                    libraryFilterButton(expanded: false)
                    libraryCreateButton(expanded: false)
                }
            }

            if !libraryFilters.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(libraryFilters.activeChips) { chip in
                            Button {
                                libraryFilters.clear(category: chip.category)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(chip.title)
                                    Image(systemName: "xmark")
                                }
                                .font(LiftTypography.compactEmphasis)
                                .foregroundStyle(Color.liftAccentText)
                                .padding(.horizontal, 11)
                                .frame(minHeight: 36)
                                .background(Color.liftBlue.opacity(0.14))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(chip.title) filter")
                        }

                        Button("Clear all") {
                            libraryFilters = ExerciseLibraryFilterSelection()
                        }
                        .font(LiftTypography.compactEmphasis)
                        .foregroundStyle(Color.liftMuted)
                        .frame(minHeight: 36)
                    }
                }
            }

            Text("\(results.count) \(results.count == 1 ? "exercise" : "exercises")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.liftMuted)

            if results.isEmpty {
                LiftEmptyState(
                    title: "No exercises found",
                    message: libraryFilters.isEmpty ? "Try another exercise name or clear your search." : "Try another search or clear the active filters.",
                    symbolName: "magnifyingglass"
                )
                if !librarySearch.isEmpty {
                    Button("Clear search") { librarySearch = "" }
                        .buttonStyle(LiftSecondaryButtonStyle())
                }
                if !libraryFilters.isEmpty {
                    Button("Clear filters") { libraryFilters = ExerciseLibraryFilterSelection() }
                        .buttonStyle(LiftSecondaryButtonStyle())
                }
            } else {

                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sections) { section in
                        // Measure each letter section as a whole when the index jumps across the list.
                        VStack(alignment: .leading, spacing: 0) {
                            Text(section.letter)
                                .font(LiftTypography.compactEmphasis)
                                .foregroundStyle(Color.liftAccentText)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .background(Color.liftCardRaised.opacity(0.7))
                                .accessibilityAddTraits(.isHeader)

                            ForEach(Array(section.results.enumerated()), id: \.element.id) { index, result in
                                libraryRow(result)
                                if index < section.results.count - 1 {
                                    Divider()
                                        .overlay(Color.liftOverlay)
                                        .padding(.leading, 78)
                                }
                            }
                        }
                        .id("library-letter-\(section.letter)")
                        .background(Color.liftCard)
                        .clipShape(RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous)
                                .stroke(Color.liftOverlay, lineWidth: 1)
                        }
                    }
                }
                .padding(.trailing, librarySearch.isEmpty && sections.count > 1 && !dynamicTypeSize.isAccessibilitySize ? 32 : 0)
            }
        }
    }

    private var librarySearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.liftAccentText)
            TextField("Search exercises", text: $librarySearch)
                .textFieldStyle(.plain)
                .focused($isLibrarySearchFocused)
            if !librarySearch.isEmpty {
                Button {
                    librarySearch = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.liftAccentText)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear exercise search")
            }
        }
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .background(Color.liftCard)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.liftOverlay, lineWidth: 1)
        }
    }

    private func libraryFilterButton(expanded: Bool) -> some View {
        Button {
            showingLibraryFilters = true
        } label: {
            Group {
                if expanded {
                    Label("Filter exercises", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(libraryFilters.isEmpty ? Color.liftMuted : Color.liftAccentText)
                            .frame(width: 44, height: 44)
                        if libraryFilters.activeCategoryCount > 0 {
                            Text("\(libraryFilters.activeCategoryCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.liftOnAccent)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Color.liftBlue)
                                .clipShape(Circle())
                                .offset(x: 2, y: 2)
                        }
                    }
                }
            }
            .foregroundStyle(libraryFilters.isEmpty ? Color.liftMuted : Color.liftAccentText)
            .padding(.horizontal, expanded ? 12 : 0)
            .frame(minHeight: 46)
            .background(expanded ? Color.liftCard : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter exercise library")
        .accessibilityValue(libraryFilters.isEmpty ? "No filters applied" : "\(libraryFilters.activeCategoryCount) filter categories applied")
    }

    private func libraryCreateButton(expanded: Bool) -> some View {
        Button {
            showingCreateLibraryExercise = true
        } label: {
            Group {
                if expanded {
                    Label("Create custom exercise", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Image(systemName: "plus")
                        .frame(width: 44, height: 44)
                }
            }
            .foregroundStyle(Color.liftAccentText)
            .padding(.horizontal, expanded ? 12 : 0)
            .frame(minHeight: 46)
            .background(expanded ? Color.liftCard : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Create custom exercise")
    }
}

private struct ExerciseLibraryAlphabetIndex: View {
    let letters: [String]
    let jumpToLetter: (String) -> Void
    @State private var selectedLetter: String?
    @State private var lastScrubbedLetter: String?
    @State private var queuedScroll: Task<Void, Never>?
    @State private var showingLetterPicker = false
    @GestureState private var isScrubbing = false

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { letter in
                    Text(letter)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(letter == selectedLetter ? Color.liftOnAccent : Color.liftAccentText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(letter == selectedLetter ? Color.liftLime : Color.clear, in: Capsule())
                }
            }
            .padding(.vertical, 4)
            .frame(width: 25)
            .background(Color.liftCard, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.liftSurfaceBorder, lineWidth: 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isScrubbing) { _, state, _ in state = true }
                    .onChanged { value in
                        let fraction = (value.location.y - 4) / max(1, geometry.size.height - 8)
                        let index = min(letters.count - 1, Int(max(0, min(1, fraction)) * CGFloat(letters.count)))
                        let letter = letters[index]
                        guard letter != lastScrubbedLetter else { return }
                        lastScrubbedLetter = letter
                        select(letter)
                    }
            )
        }
        .frame(width: LiftDesign.minimumTouchTarget)
        .frame(maxHeight: max(LiftDesign.minimumTouchTarget, CGFloat(letters.count) * 13 + 8))
        .overlay(alignment: .trailing) {
            if isScrubbing, let selectedLetter {
                Text(selectedLetter)
                    .font(.largeTitle.bold())
                    .foregroundStyle(Color.liftOnAccent)
                    .frame(width: 64, height: 64)
                    .background(Color.liftLime, in: RoundedRectangle(cornerRadius: 16))
                    .offset(x: -48)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: isScrubbing) { _, dragging in
            if !dragging { lastScrubbedLetter = nil }
        }
        .onChange(of: letters) {
            cancelQueuedScroll()
            if let selectedLetter, !letters.contains(selectedLetter) { self.selectedLetter = nil }
        }
        .onDisappear(perform: cancelQueuedScroll)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Exercise alphabet")
        .accessibilityValue(selectedLetter ?? "Choose a letter")
        .accessibilityHint("Adjust to jump to the next or previous letter")
        .accessibilityIdentifier("library.alphabetScrubber")
        .accessibilityAdjustableAction { direction in
            let index = selectedLetter.flatMap { letters.firstIndex(of: $0) }
            switch direction {
            case .increment: select(letters[min(letters.count - 1, (index ?? -1) + 1)])
            case .decrement: select(letters[max(0, (index ?? letters.count) - 1)])
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Choose a letter")) { showingLetterPicker = true }
        .sheet(isPresented: $showingLetterPicker) {
            NavigationStack {
                List(letters, id: \.self) { letter in
                    Button(letter) {
                        select(letter)
                        showingLetterPicker = false
                    }
                }
                .navigationTitle("Jump to letter")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingLetterPicker = false }
                    }
                }
            }
        }
    }

    private func select(_ letter: String) {
        selectedLetter = letter
        guard queuedScroll == nil else { return }
        queuedScroll = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(33)) }
            catch { return }
            queuedScroll = nil
            if let selectedLetter { jumpToLetter(selectedLetter) }
        }
    }

    private func cancelQueuedScroll() {
        queuedScroll?.cancel()
        queuedScroll = nil
    }
}
