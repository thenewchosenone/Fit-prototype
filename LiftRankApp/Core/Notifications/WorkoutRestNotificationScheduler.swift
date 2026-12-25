import Foundation
import UserNotifications
import Combine

protocol WorkoutRestNotificationScheduling {
    func schedule(endsAt: Date, exerciseName: String)
    func cancel()
}

enum WorkoutRestAlertStatus: Equatable {
    case inactive
    case checking
    case scheduled
    case quiet
    case blocked
    case failed
}

final class SystemWorkoutRestNotificationScheduler: WorkoutRestNotificationScheduling, ObservableObject {
    static let shared = SystemWorkoutRestNotificationScheduler()

    @Published private(set) var status: WorkoutRestAlertStatus = .inactive

    private let identifier = "liftrank-active-rest-timer"
    private let inactivityIdentifier = "liftrank-open-workout-reminder"
    private let center: UNUserNotificationCenter
    private let revisionLock = NSLock()
    private var revision = 0

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func schedule(endsAt: Date, exerciseName: String) {
        let scheduledRevision = advanceRevision()
        report(.checking, revision: scheduledRevision)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.getNotificationSettings { [weak self] settings in
            guard let self, self.isCurrent(scheduledRevision) else { return }
            switch settings.authorizationStatus {
            case .authorized, .ephemeral:
                self.addRequest(endsAt: endsAt, exerciseName: exerciseName, revision: scheduledRevision, success: .scheduled)
            case .provisional:
                self.addRequest(endsAt: endsAt, exerciseName: exerciseName, revision: scheduledRevision, success: .quiet)
            case .notDetermined:
                self.center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                    if granted {
                        self?.addRequest(endsAt: endsAt, exerciseName: exerciseName, revision: scheduledRevision, success: .scheduled)
                    } else {
                        self?.report(error == nil ? .blocked : .failed, revision: scheduledRevision)
                    }
                }
            default:
                self.report(.blocked, revision: scheduledRevision)
            }
        }
    }

    func cancel() {
        let canceledRevision = advanceRevision()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        report(.inactive, revision: canceledRevision)
    }

    func scheduleInactivityReminder(at date: Date, workoutName: String) {
        center.getNotificationSettings { [weak self] settings in
            guard let self,
                  [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
            let content = UNMutableNotificationContent()
            content.title = "Workout still open?"
            content.body = "\(workoutName) has been open for a while. Finish it or pause it when you’re done."
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: self.inactivityIdentifier,
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
            )
            self.center.removePendingNotificationRequests(withIdentifiers: [self.inactivityIdentifier])
            self.center.add(request)
        }
    }

    func cancelInactivityReminder() {
        center.removePendingNotificationRequests(withIdentifiers: [inactivityIdentifier])
    }

    private func advanceRevision() -> Int {
        revisionLock.lock()
        defer { revisionLock.unlock() }
        revision &+= 1
        return revision
    }

    private func isCurrent(_ scheduledRevision: Int) -> Bool {
        revisionLock.lock()
        defer { revisionLock.unlock() }
        return revision == scheduledRevision
    }

    private func addRequest(endsAt: Date, exerciseName: String, revision scheduledRevision: Int, success: WorkoutRestAlertStatus) {
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = "Your rest timer has finished."
        content.sound = .default
        content.userInfo = ["local_destination": "active_workout"]
        let interval = max(1, endsAt.timeIntervalSinceNow)
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        )
        revisionLock.lock()
        defer { revisionLock.unlock() }
        guard revision == scheduledRevision else { return }
        center.add(request) { [weak self] error in
            self?.report(error == nil ? success : .failed, revision: scheduledRevision)
        }
    }

    private func report(_ status: WorkoutRestAlertStatus, revision scheduledRevision: Int) {
        guard isCurrent(scheduledRevision) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(scheduledRevision) else { return }
            self.status = status
        }
    }
}

@MainActor
final class WorkoutTodayReminderScheduler {
    static let shared = WorkoutTodayReminderScheduler()
    private let center = UNUserNotificationCenter.current()
    private var revision = 0
    private let identifiers = (0..<48).map { "liftrank-workout-session-\($0)" }
        + (1...7).map { "liftrank-workout-day-\($0)" }

    static func reminderDate(on day: Date, minutesAfterMidnight: Int, calendar: Calendar = .current) -> Date? {
        guard (0..<1440).contains(minutesAfterMidnight) else { return nil }
        return calendar.date(bySettingHour: minutesAfterMidnight / 60,
                             minute: minutesAfterMidnight % 60, second: 0, of: day)
    }

    static func missedReminderDate(on day: Date, minutesAfterMidnight: Int, calendar: Calendar = .current) -> Date? {
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
        return reminderDate(on: nextDay, minutesAfterMidnight: minutesAfterMidnight, calendar: calendar)
    }

    static func upcomingReminders(
        dayEnabled: Bool,
        missedEnabled: Bool,
        sessions: [(date: Date, name: String)],
        minutesAfterMidnight: Int,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> [(date: Date, name: String, missed: Bool)] {
        sessions.flatMap { session -> [(date: Date, name: String, missed: Bool)] in
            var reminders: [(date: Date, name: String, missed: Bool)] = []
            if dayEnabled,
               let date = reminderDate(on: session.date, minutesAfterMidnight: minutesAfterMidnight, calendar: calendar),
               date > referenceDate {
                reminders.append((date, session.name, false))
            }
            if missedEnabled,
               let date = missedReminderDate(on: session.date, minutesAfterMidnight: minutesAfterMidnight, calendar: calendar),
               date > referenceDate {
                reminders.append((date, session.name, true))
            }
            return reminders
        }.sorted { $0.date < $1.date }.prefix(48).map { $0 }
    }

    func schedule(dayEnabled: Bool, missedEnabled: Bool, sessions: [(date: Date, name: String)], minutesAfterMidnight: Int) async throws {
        revision += 1
        let requestRevision = revision
        let pending = await center.pendingNotificationRequests()
        guard requestRevision == revision else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers + pending.filter {
            $0.identifier.hasPrefix("liftrank-workout-session-")
        }.map(\.identifier))
        guard dayEnabled || missedEnabled, !sessions.isEmpty else { return }
        let settings = await center.notificationSettings()
        guard requestRevision == revision else { return }
        let authorized: Bool
        if settings.authorizationStatus == .notDetermined {
            authorized = try await center.requestAuthorization(options: [.alert, .sound])
        } else {
            authorized = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        }
        guard requestRevision == revision else { return }
        guard authorized else {
            throw NSError(domain: "WorkoutReminders", code: 1, userInfo: [NSLocalizedDescriptionKey: "Workout reminders are blocked. Enable notifications in iOS Settings."])
        }
        let upcoming = Self.upcomingReminders(
            dayEnabled: dayEnabled,
            missedEnabled: missedEnabled,
            sessions: sessions,
            minutesAfterMidnight: minutesAfterMidnight
        )
        let batchID = UUID().uuidString
        for (index, session) in upcoming.enumerated() {
            guard requestRevision == revision else { return }
            let content = UNMutableNotificationContent()
            content.title = session.missed ? "Missed workout" : "Workout today"
            content.body = session.missed
                ? "Your schedule has an unfinished workout."
                : "A workout is on your schedule today."
            content.sound = .default
            content.userInfo = ["local_destination": "workout_today"]
            let identifier = "liftrank-workout-session-\(batchID)-\(index)"
            try await center.add(UNNotificationRequest(
                identifier: identifier, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: session.date), repeats: false)
            ))
            if requestRevision != revision {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                return
            }
        }
    }
}
