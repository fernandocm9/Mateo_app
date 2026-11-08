// Target membership: Runner ONLY. Requires iOS 16.2+.
import ActivityKit
import Flutter
import UIKit

@available(iOS 16.2, *)
@MainActor
final class MateoLiveActivityBridge {
    private let channel: FlutterMethodChannel
    private var pending: Task<Void, Never>?
    private var observers: [String: Task<Void, Never>] = [:]
    private let dismissedKey = "mateo.dismissedLiveActivityEntries"

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "mateo/live_activities", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return }
            guard call.method == "sync" else {
                result(FlutterMethodNotImplemented)
                return
            }
            guard let payload = call.arguments as? [String: Any],
                  let name = payload["name"] as? String,
                  let rows = payload["timers"] as? [[String: Any]] else {
                result(FlutterError(code: "invalid_arguments", message: "Invalid timer data.", details: nil))
                return
            }
            // The previous task finishes before the next reconciliation starts.
            let previous = self.pending
            self.pending = Task { @MainActor [weak self] in
                await previous?.value
                guard let self = self else { return }
                do {
                    let warning = try await self.sync(name: name, rows: rows)
                    result(warning.map { ["warning": $0] } ?? [:])
                } catch {
                    result(FlutterError(code: "live_activity_failed",
                        message: "Live Activity could not update: \(error.localizedDescription). Your data is saved.",
                        details: nil))
                }
            }
        }
    }

    private var dismissed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: dismissedKey) }
    }

    private func observe(_ activity: Activity<MateoActivityAttributes>) {
        guard observers[activity.id] == nil else { return }
        observers[activity.id] = Task { @MainActor [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self = self else { return }
                if state == .dismissed {
                    var ids = self.dismissed
                    ids.insert(activity.attributes.entryID)
                    self.dismissed = ids
                    break
                }
                if state == .ended { break }
            }
            self?.observers.removeValue(forKey: activity.id)
        }
    }

    private func sync(name: String, rows: [[String: Any]]) async throws -> String? {
        // Validate the entire request before ending or creating any activity.
        var states: [String: MateoActivityAttributes.ContentState] = [:]
        for row in rows {
            guard let id = row["id"] as? String,
                  let kind = row["kind"] as? String,
                  let start = row["start"] as? NSNumber,
                  let side = row["side"] as? String,
                  start.doubleValue.isFinite,
                  ["Sleep", "Breastfeed", "Bottle Feed", "Combo Feed"].contains(kind) else {
                throw NSError(domain: "Mateo", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid timer data"])
            }
            states[id] = .init(babyName: name, kind: kind,
                startedAt: Date(timeIntervalSince1970: start.doubleValue), side: side)
        }
        let desired = Set(states.keys)
        var handled = Set<String>()
        for activity in Activity<MateoActivityAttributes>.activities {
            let id = activity.attributes.entryID
            guard let state = states[id], !handled.contains(id) else {
                // End timers that were stopped/deleted, and any duplicate instances.
                await activity.end(nil, dismissalPolicy: .immediate)
                continue
            }
            if activity.activityState == .dismissed {
                var ids = dismissed
                ids.insert(id)
                dismissed = ids
                handled.insert(id)
                continue
            }
            if activity.activityState == .ended { continue }
            handled.insert(id)
            observe(activity)
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        dismissed = dismissed.intersection(desired)
        guard !states.isEmpty else { return nil }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return "Live Activities are disabled. Enable them for Mateo in iOS Settings. Your timers are saved."
        }
        // Requests must be made while the app is visible. Dart resyncs on resume.
        guard UIApplication.shared.applicationState == .active else { return nil }
        for id in desired.sorted() where !handled.contains(id) && !dismissed.contains(id) {
            guard let state = states[id] else { continue }
            let activity = try Activity<MateoActivityAttributes>.request(
                attributes: MateoActivityAttributes(entryID: id),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            observe(activity)
        }
        return nil
    }
}
