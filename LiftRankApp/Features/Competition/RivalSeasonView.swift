import SwiftUI

struct RivalSeasonView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var track: RivalSeason.Track = .improvement
    @State private var snapshot: (key: Access, season: RivalSeason)?
    @State private var error: String?
    @State private var requestID = UUID()
    @State private var opening: UUID?
    @State private var profileError: String?
    var compact = true

    private struct Access: Equatable {
        let viewer: UUID
        let generation: UUID
        let blocks: Set<UserBlockRecord>
        let authorized: Bool
    }

    private var access: Access {
        Access(viewer: appState.currentProfile.id, generation: appState.remotePresentationGeneration,
               blocks: Set(appState.accountSocialStore.blocks),
               authorized: scenePhase == .active && appState.canPresentRemoteData &&
                   (appState.isDemoMode || appState.isAuthenticated))
    }

    var body: some View {
        VStack(spacing: 0) {
            if compact {
                if let snapshot, snapshot.key == access {
                    NavigationLink {
                        RivalSeasonView(compact: false)
                    } label: {
                        headline(snapshot.season)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.season")
                } else if error != nil {
                    Button("Retry monthly standings", systemImage: "arrow.clockwise") {
                        Task { await load() }
                    }.frame(minHeight: 44)
                }
            } else {
                AppBackground {
                    ScrollView {
                        if let snapshot, snapshot.key == access {
                            standings(snapshot.season)
                        } else if let error {
                            LiftEmptyState(title: "Season unavailable", message: error,
                                           actionTitle: "Retry", action: { Task { await load() } })
                        } else {
                            ProgressView("Checking standings…").padding()
                        }
                    }
                    .refreshable { await load() }
                }
                .navigationTitle("Monthly season")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
            }
        }
        .onDisappear { opening = nil }
        .task(id: access) { await load() }
        .task(id: snapshot?.season.asOf) {
            guard let snapshot, snapshot.key == access else { return }
            let season = snapshot.season
            let midnight = RivalSeason.calendar.dateInterval(of: .day, for: season.asOf)?.end ?? season.endsAt
            do { try await Task.sleep(for: .seconds(max(1, midnight.timeIntervalSince(season.asOf)))) }
            catch { return }
            guard snapshot.key == access, !Task.isCancelled else { return }
            await load(rollingOver: true)
        }
    }

    private func headline(_ season: RivalSeason) -> some View {
        let viewer = access.viewer
        let rows = season.results[track] ?? []
        let own = rows.first { $0.id == viewer }
        let month = season.startsAt.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(month) season", systemImage: "trophy.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.liftAccentText)
                Spacer(minLength: 4)
                Text(season.daysRemaining == 1 ? "Last day" : "\(season.daysRemaining) days left")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.liftMuted)
                if compact { Image(systemName: "chevron.right").font(.caption.bold()) }
            }
            if let own {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))) {
                    Text("#\(own.rank)").font(.largeTitle.bold()).monospacedDigit()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(value(own)).font(.headline).monospacedDigit()
                        if let rival = season.nextRival(for: viewer, track: track) {
                            let gap = (rival.score - own.score).formatted(.number.precision(.fractionLength(0...2)))
                            let units = track == .improvement ? "percentage points" : (gap == "1" ? "day" : "days")
                            Text("\(gap) \(units) behind \(rival.name)").font(.subheadline).foregroundStyle(Color.liftMuted)
                        } else if own.rank == 1 {
                            Text("Leading this month").font(.subheadline).foregroundStyle(Color.liftMuted)
                        }
                    }
                }
            } else {
                Text(track == .improvement ? "Improve a verified lift" : "Log a verified lift day")
                    .font(LiftTypography.cardTitle)
                Text(track == .improvement ? "Beat your first mark on the same lift this month." : "Each UTC date counts once.")
                    .font(.subheadline).foregroundStyle(Color.liftMuted)
            }
        }
        .foregroundStyle(Color.liftText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background {
            LinearGradient(colors: [Color.liftControlTint.opacity(0.15), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: LiftDesign.cardRadius, style: .continuous))
        }
        .homePanelStyle()
    }

    private func value(_ row: RivalSeason.Standing) -> String {
        if track == .consistency { return row.score == 1 ? "1 lift day" : "\(Int(row.score)) lift days" }
        let gain = row.score.formatted(.number.precision(.fractionLength(0...2)))
        return "+\(gain)% · \(row.movement?.title ?? "Improvement")"
    }

    private func standings(_ season: RivalSeason) -> some View {
        let rows = season.results[track] ?? []
        return VStack(alignment: .leading, spacing: 16) {
            Picker("Competition", selection: $track) {
                ForEach(RivalSeason.Track.allCases, id: \.self) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("season.track")
            headline(season)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track)
            Text(track == .improvement
                 ? "Your best percentage gain over your first verified public single on the same movement this month. Equal scores share a rank."
                 : "Each UTC day with a verified public single counts once, regardless of the number of lifts. Equal scores share a rank.")
                .font(.subheadline).foregroundStyle(Color.liftMuted)
            if appState.isDemoMode {
                Text("Sample standings · Demo account").font(.caption.bold()).foregroundStyle(Color.liftAccentText)
            }
            Text("Leaders and nearby rivals").font(LiftTypography.sectionTitle)
            if let profileError { Text(profileError).foregroundStyle(Color.liftRed) }
            if rows.isEmpty { Text("No qualifying lifts yet.").foregroundStyle(Color.liftMuted) }
            ForEach(rows) { row in
                let mine = row.id == access.viewer
                Button {
                    Task { await openProfile(row.id) }
                } label: {
                    HStack(spacing: 12) {
                        Text("#\(row.rank)").font(.headline.monospacedDigit()).foregroundStyle(mine ? Color.liftAccentText : Color.liftMuted)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mine ? "You" : row.name).font(LiftTypography.rowEmphasis)
                            Text(value(row)).font(.subheadline).foregroundStyle(Color.liftMuted)
                        }
                        Spacer(minLength: 0)
                        if opening == row.id { ProgressView() }
                        else if !mine { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.liftMuted) }
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(mine || opening != nil)
                .accessibilityIdentifier(mine ? "season.you" : "season.rival.\(row.id)")
                Divider().overlay(Color.liftSeparator)
            }
            Text("Resets on \(season.endsAt.formatted(Date.FormatStyle(timeZone: .gmt).month().day())) at 00:00 UTC. Only eligible public lifts count. Private workouts stay private.")
                .font(.caption).foregroundStyle(Color.liftMuted)
            Button("Compare lifts", systemImage: "person.2") { appState.router.sheet = .compete(.init()) }
                .frame(minHeight: 44)
        }
        .padding(LiftDesign.screenHorizontalPadding)
        .padding(.bottom, 50)
    }

    private func load(rollingOver: Bool = false) async {
        let key = access
        let request = UUID()
        requestID = request
        if !rollingOver { snapshot = nil }
        error = nil
        profileError = nil
        opening = nil
        guard key.authorized else { return }
        do {
            let season = try await appState.serviceContainer.leaderboards.monthlySeason(viewerID: key.viewer)
            guard key == access, requestID == request, !Task.isCancelled else { return }
            let visible = season.results.mapValues { rows in rows.filter { !appState.isBlocked($0.id) } }
            snapshot = (key, RivalSeason(startsAt: season.startsAt, endsAt: season.endsAt, asOf: season.asOf, results: visible))
        } catch LiftRankServiceError.configurationMissing {
            guard key == access, requestID == request, !Task.isCancelled else { return }
            snapshot = nil
            if !compact { error = "Monthly standings are unavailable on this server." }
        } catch {
            guard key == access, requestID == request, !Task.isCancelled else { return }
            snapshot = nil
            self.error = appState.userMessage(error)
        }
    }

    private func openProfile(_ id: UUID) async {
        let key = access
        guard snapshot?.key == key, opening == nil, !appState.isBlocked(id) else { return }
        opening = id
        profileError = nil
        defer { if opening == id { opening = nil } }
        do {
            let athlete = try await appState.profileStore.publicProfile(userID: id)
            guard let athlete, key == access, opening == id, !appState.isBlocked(id) else {
                throw LiftRankServiceError.permissionDenied
            }
            appState.selectedProfile = athlete
        } catch {
            if access == key && opening == id { profileError = "This profile is unavailable. Refresh the standings and try again." }
        }
    }
}
