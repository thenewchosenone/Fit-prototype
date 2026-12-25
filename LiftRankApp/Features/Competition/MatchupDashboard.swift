import SwiftUI

extension Color {
    static var matchupRival: Color {
        LiftAccentSelection.shared.value == .orange ? LiftAccent.periwinkle.text : .liftOrange
    }
}

/// Head-to-head uses only the permitted, setup-matched rows for this pair and date range.
struct MatchupDashboard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let viewer: UserProfile
    let opponent: UserProfile
    let viewerIsFirst: Bool
    let matches: [RivalLiftComparison]
    let catalog: [TrainingExerciseCatalogItem]
    @Binding var group: LiftComparisonGroup
    let estimated: Bool
    let unit: UnitSystem
    let changeOpponent: () -> Void
    let showDetails: (RivalLiftComparison) -> Void

    private var first: UserProfile { viewerIsFirst ? viewer : opponent }
    private var second: UserProfile { viewerIsFirst ? opponent : viewer }
    private var firstName: String { viewerIsFirst ? "You" : opponent.displayName }
    private var secondName: String { viewerIsFirst ? opponent.displayName : "You" }

    var body: some View {
        let catalogByID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { item, _ in item })
        let matchedItems = matches.reduce(into: [UUID: TrainingExerciseCatalogItem]()) { result, match in
            let lift = match.ownLift
            let movement = lift.competitiveMovement ?? CompetitiveMovement.resolve(exerciseID: lift.exerciseID)
            result[match.id] = catalogByID[movement?.rawValue ?? lift.exerciseID] ?? catalogByID[lift.exerciseID]
        }
        let grouped = LiftComparisonGroup.shortcuts.reduce(into: [LiftComparisonGroup: [RivalLiftComparison]]()) { groups, key in
            groups[key] = matches.filter { key.matches($0.ownLift, bodyPart: matchedItems[$0.id]?.bodyPart) }
        }
        let score = LiftMatchup(grouped[group] ?? [], estimated: estimated, viewerIsFirst: viewerIsFirst)
        VStack(alignment: .leading, spacing: 16) {
            shortcuts(grouped)
            if score.rows.isEmpty {
                Text("No matching shared sets for \(group.shortTitle).")
                    .font(.headline)
                Text("Try a different group or date range.")
                    .foregroundStyle(Color.liftTextSecondary)
                Button("Change opponent", systemImage: "person.2", action: changeOpponent)
                    .frame(minHeight: 44)
            } else {
                scoreboard(score)
                chart(score)
                tape(score, items: matchedItems)
            }
        }
        .monospacedDigit()
    }

    private func shortcuts(_ grouped: [LiftComparisonGroup: [RivalLiftComparison]]) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(LiftComparisonGroup.shortcuts) { key in
                        let count = grouped[key]?.count ?? 0
                        Button { group = key } label: {
                            HStack(spacing: 5) {
                                Text(key.shortTitle)
                                Text("\(count)").font(.caption.bold())
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.1), in: Capsule())
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(key == group ? Color.liftAccentText : Color.liftTextSecondary)
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(key == group ? Color.liftAccentText.opacity(0.16) : Color.liftCard, in: Capsule())
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(key == group ? .isSelected : [])
                        .accessibilityLabel("\(key.shortTitle), \(count) matched")
                        .accessibilityIdentifier("comparison.group.\(key.rawValue)")
                        .id(key)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: group, initial: true) { _, value in
                reader.scrollTo(value, anchor: .center)
            }
        }
    }

    private func scoreboard(_ score: LiftMatchup) -> some View {
        LiftCard {
            VStack(spacing: 12) {
                Text(estimated ? "Combined estimated 1RM" : "Combined recorded load")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.liftTextSecondary)
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 6))) {
                    athlete(first, total: score.firstTotal, color: .liftAccentText)
                    VStack(spacing: 5) {
                        Text("Lifts led")
                        HStack(spacing: 6) {
                            Text("\(score.firstWins)").foregroundStyle(Color.liftAccentText)
                            Text("–").foregroundStyle(Color.liftMuted)
                            Text("\(score.secondWins)").foregroundStyle(Color.matchupRival)
                        }
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Lifts led, \(firstName) \(score.firstWins), \(secondName) \(score.secondWins)")
                        .accessibilityIdentifier("comparison.score")
                        Text("\(score.rows.count) matched")
                        if score.ties > 0 { Text("\(score.ties) tied") }
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(Color.liftTextSecondary)
                    .fixedSize(horizontal: true, vertical: false)
                    athlete(second, total: score.secondTotal, color: .matchupRival)
                }
                Text(lead(score.difference, firstValue: score.firstTotal, secondValue: score.secondTotal))
                    .font(.subheadline.bold()).multilineTextAlignment(.center)
                    .accessibilityIdentifier("comparison.lead")
                VStack(spacing: 6) {
                    GeometryReader { geo in
                        Capsule().fill(Color.matchupRival)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(Color.liftAccentText).frame(width: geo.size.width * score.firstShare)
                            }
                            .clipShape(Capsule())
                    }
                    .frame(height: 7).accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(percent(score.firstShare)).foregroundStyle(Color.liftAccentText)
                            Spacer()
                            Text("Load share").foregroundStyle(Color.liftTextSecondary)
                            Spacer()
                            Text(percent(1 - score.firstShare)).foregroundStyle(Color.matchupRival)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Load share").foregroundStyle(Color.liftTextSecondary)
                            Text("\(firstName) · \(percent(score.firstShare))").foregroundStyle(Color.liftAccentText)
                            Text("\(secondName) · \(percent(1 - score.firstShare))").foregroundStyle(Color.matchupRival)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Load share, \(firstName) \(percent(score.firstShare)), \(secondName) \(percent(1 - score.firstShare))")
                }
            }
        }
    }

    @ViewBuilder private func athlete(_ profile: UserProfile, total: Double, color: Color) -> some View {
        let content = VStack(spacing: 4) {
            ProfileAvatar(profile: profile, size: 42, accent: color).accessibilityHidden(true)
            HStack(spacing: 3) {
                Text(profile.displayName).font(.subheadline.weight(.semibold))
                if profile.id == opponent.id { Image(systemName: "chevron.down").font(.caption2.bold()) }
            }
            Text(weight(total)).font(.headline.bold()).foregroundStyle(color)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        if profile.id == opponent.id {
            Button(action: changeOpponent) { content }
                .buttonStyle(.plain)
                .accessibilityLabel("Change opponent, \(profile.displayName), \(weight(total))")
                .accessibilityIdentifier("comparison.changeOpponent")
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private func lead(_ difference: Double, firstValue: Double, secondValue: Double) -> String {
        guard difference != 0 else { return "Tied" }
        let viewerLeads = (difference > 0) == viewerIsFirst
        let leader = viewerLeads ? "You lead" : "You trail \(opponent.displayName)"
        let margin = abs(difference) / (viewerIsFirst ? secondValue : firstValue)
        let amount = MeasurementFormatting.displayWeight(abs(difference), unit: unit) < 0.05
            ? "<0.1 \(unit.shortLabel)" : weight(abs(difference))
        return "\(leader) by \(amount) · \(percent(margin))"
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)))
    }

    private func weight(_ kilograms: Double) -> String {
        MeasurementFormatting.formatDisplayedWeight(kilograms, unit: unit) {
            $0.formatted(.number.precision(.fractionLength(0...1)))
        }
    }

    private func chart(_ score: LiftMatchup) -> some View {
        let axes = score.rows.count > 8 ? Array(score.rows.sorted { $0.maximum > $1.maximum }.prefix(8)) : score.rows
        return VStack(alignment: .leading, spacing: 8) {
            Text(axes.count >= 3 ? "Strength profile" : "Load balance")
                .font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { radarLegend(firstName, secondName) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { radarLegend(firstName, secondName) }
            }
            if axes.count >= 3 {
                if score.rows.count > 8 {
                    Text("Top 8 of \(score.rows.count) shared setups").font(.caption).foregroundStyle(Color.liftTextSecondary)
                }
                GeometryReader { geo in
                    radarGraphic(axes)
                        .contentShape(Rectangle())
                        .onTapGesture { point in
                            let angle = atan2(point.x - geo.size.width / 2, geo.size.height / 2 - point.y)
                            let index = Int((angle * Double(axes.count) / (2 * .pi)).rounded())
                            showDetails(axes[(index + axes.count) % axes.count].comparison)
                        }
                }
                .frame(height: 196)
                .accessibilityHidden(true)
            } else {
                ZStack {
                    Circle().stroke(Color.matchupRival, lineWidth: 13)
                    Circle().trim(from: 0, to: score.firstShare).stroke(Color.liftAccentText, lineWidth: 13)
                        .rotationEffect(.degrees(-90))
                    Text(percent(score.firstShare)).font(.headline).foregroundStyle(Color.liftAccentText)
                }
                .frame(height: 112).padding(10).frame(maxWidth: .infinity)
                .accessibilityLabel("\(firstName) \(percent(score.firstShare)) of load")
            }
            if !typeSize.isAccessibilitySize {
                DisclosureGroup("Chart values") {
                    ForEach(Array(axes.enumerated()), id: \.element.id) { index, row in
                        Button { showDetails(row.comparison) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(index + 1). \(row.comparison.ownLift.exerciseName)").bold()
                                Text("\(firstName) \(weight(row.first)) · \(secondName) \(weight(row.second))")
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.subheadline).frame(minHeight: 44)
            }
        }
    }
    @ViewBuilder private func radarLegend(_ firstName: String, _ secondName: String) -> some View {
        Label { Text(firstName) } icon: {
            Image(systemName: "circle.fill")
                .foregroundStyle(Color.liftAccentText)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
        Label { Text(secondName) } icon: {
            Image(systemName: "square.fill")
                .foregroundStyle(Color.matchupRival)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
    }

    private func radarGraphic(_ axes: [LiftMatchup.Row]) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(size.height / 2 - 18, size.width / 2 - 54))
            guard radius > 0, let maximum = axes.map(\.maximum).max() else { return }
            let resolution = 2 * Double.pi / Double(axes.count)

            func point(_ axis: Int, at fraction: Double) -> CGPoint {
                let angle = resolution * Double(axis) - .pi / 2
                return CGPoint(x: center.x + CGFloat(cos(angle) * fraction) * radius,
                               y: center.y + CGFloat(sin(angle) * fraction) * radius)
            }

            func polygon(_ points: [CGPoint]) -> Path {
                Path { path in
                    path.addLines(points)
                    path.closeSubpath()
                }
            }

            for fraction in [0.25, 0.5, 0.75, 1] {
                let ring = polygon(axes.indices.map { point($0, at: fraction) })
                context.stroke(ring, with: .color(.liftSurfaceBorder))
            }
            for axis in axes.indices {
                let end = point(axis, at: 1)
                context.stroke(Path { path in
                    path.move(to: center)
                    path.addLine(to: end)
                }, with: .color(.liftSurfaceBorder))
                let delta = end.x - center.x
                let centered = abs(delta) < 10
                let anchor: UnitPoint = centered ? .center : delta > 0 ? .leading : .trailing
                let labelPoint = CGPoint(x: end.x + (centered ? 0 : delta > 0 ? 6 : -6),
                                         y: end.y + (centered ? (end.y < center.y ? -9 : 9) : 0))
                let availableWidth = centered ? size.width : (delta > 0 ? size.width - labelPoint.x : labelPoint.x)
                let font = Font.system(size: 12, weight: .semibold)
                let full = context.resolve(Text("\(axis + 1) \(shortName(axes[axis]))").font(font).foregroundColor(.liftText))
                let label = full.measure(in: size).width <= availableWidth ? full
                    : context.resolve(Text("\(axis + 1)").font(font).foregroundColor(.liftText))
                context.draw(label, at: labelPoint, anchor: anchor)
            }

            for first in [false, true] {
                let color = first ? Color.liftAccentText : Color.matchupRival
                let points = axes.indices.map { point($0, at: (first ? axes[$0].first : axes[$0].second) / maximum) }
                let outline = polygon(points)
                context.fill(outline, with: .color(color.opacity(0.12)))
                context.stroke(outline, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: first ? [] : [5, 3]))
                for point in points {
                    let size: CGFloat = first ? 4 : 7
                    let marker = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                    context.fill(first ? Path(ellipseIn: marker) : Path(marker), with: .color(color))
                }
            }
        }
    }

    private func shortName(_ row: LiftMatchup.Row) -> String {
        let lift = row.comparison.ownLift
        return switch lift.competitiveMovement ?? CompetitiveMovement.resolve(exerciseID: lift.exerciseID) {
        case .barbellBenchPress: "Bench"
        case .backSquat: "Squat"
        case .conventionalDeadlift: "Deadlift"
        case .sumoDeadlift: "Sumo DL"
        case .standingBarbellOverheadPress: "Overhead"
        case .dumbbellBenchPress: "DB bench"
        case .bentOverBarbellRow: "Barbell row"
        case nil: lift.exerciseName
        }
    }

    private func tape(_ score: LiftMatchup, items: [UUID: TrainingExerciseCatalogItem]) -> some View {
        let maximum = score.rows.map(\.maximum).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("Tale of the tape").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Shared scale up to \(weight(maximum))")
                .font(.caption).foregroundStyle(Color.liftTextSecondary)
            ForEach(score.rows) { row in
                Divider()
                Button { showDetails(row.comparison) } label: {
                    tapeRow(row, item: items[row.id], maximum: maximum)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows both sets and their sources")
                .accessibilityIdentifier("comparison.lift.\(row.comparison.ownLift.exerciseID)")
            }
        }
    }

    private func tapeRow(_ row: LiftMatchup.Row, item: TrainingExerciseCatalogItem?, maximum: Double) -> some View {
        let left = viewerIsFirst ? row.comparison.ownLift : row.comparison.rivalLift
        let right = viewerIsFirst ? row.comparison.rivalLift : row.comparison.ownLift
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let item, !typeSize.isAccessibilitySize {
                    ExerciseCatalogIcon(exercise: item).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(left.exerciseName).font(.subheadline.bold())
                    Text(lead(row.difference, firstValue: row.first, secondValue: row.second))
                        .font(.caption.weight(.medium)).foregroundStyle(Color.liftTextSecondary)
                    if left.weightPerHand == true { Text("Per hand").font(.caption) }
                    if !estimated && left.repetitions != right.repetitions { Text("Different reps").font(.caption) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.liftMuted)
            }
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
                tapeValue(row.first, lift: left, name: firstName, color: .liftAccentText, leading: row.difference > 0)
                if !typeSize.isAccessibilitySize { Spacer() }
                tapeValue(row.second, lift: right, name: secondName, color: .matchupRival, leading: row.difference < 0)
            }
            HStack(spacing: 5) {
                GeometryReader { geo in
                    Capsule().fill(Color.liftAccentText.opacity(0.15)).overlay(alignment: .trailing) {
                        Capsule().fill(Color.liftAccentText).frame(width: geo.size.width * row.first / maximum)
                    }
                }
                GeometryReader { geo in
                    Capsule().fill(Color.matchupRival.opacity(0.15)).overlay(alignment: .leading) {
                        Capsule().fill(Color.matchupRival).frame(width: geo.size.width * row.second / maximum)
                    }
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func tapeValue(_ value: Double, lift: LiftSubmission, name: String, color: Color, leading: Bool) -> some View {
        let label = estimated ? weight(value) : "\(weight(value)) × \(lift.repetitions)"
        return VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(Color.liftTextSecondary)
            HStack(spacing: 4) {
                if leading { Image(systemName: "trophy.fill").font(.caption) }
                Text(label).font(.subheadline.weight(leading ? .bold : .medium))
            }
            .foregroundStyle(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(label)\(leading ? ", winner" : "")")
    }
}

struct ComparisonDates: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: SavedComparisonSettings
    let apply: (SavedComparisonSettings) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    bound("From", key: \.start, date: draft.rangeStartUTC)
                    bound("Through", key: \.through, date: draft.rangeEndUTC?.addingTimeInterval(-86_400))
                } footer: {
                    Text(draft.isValid ? "Includes both dates, using UTC days." : "Choose a valid range with From on or before Through.")
                }
                Button("All time") {
                    draft.start = nil
                    draft.through = nil
                }
            }
            .environment(\.timeZone, .gmt)
            .navigationTitle("Date range")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(draft); dismiss() }.disabled(!draft.isValid)
                }
            }
        }
        .tint(Color.liftAccentText)
    }

    @ViewBuilder private func bound(_ title: String, key: WritableKeyPath<SavedComparisonSettings, String?>, date: Date?) -> some View {
        Toggle(title, isOn: Binding(get: { draft[keyPath: key] != nil }, set: { enabled in
            draft[keyPath: key] = enabled ? Date.now.ISO8601Format(.iso8601.year().month().day()) : nil
        }))
        if let date {
            DatePicker("\(title) date", selection: Binding(get: { date }, set: {
                draft[keyPath: key] = $0.ISO8601Format(.iso8601.year().month().day())
            }), displayedComponents: .date)
        }
    }
}
