// Target membership: Runner AND MateoLiveActivityExtension.
import ActivityKit
import AppIntents
import Foundation

@available(iOS 16.2, *)
struct MateoActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var babyName: String
        var kind: String
        var startedAt: Date
        var side: String
    }
    var entryID: String
}

@MainActor
enum MateoLiveActivityDismissals {
    private static let key = "mateo.dismissedLiveActivityEntries"

    static var entryIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }
}

@available(iOS 17.0, *)
struct StopMateoLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Live Activity"

    @Parameter(title: "Live Activity ID")
    var activityID: String

    init() {}

    init(activityID: String) {
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let activity = Activity<MateoActivityAttributes>.activities.first(where: {
            $0.id == activityID
        }) else { return .result() }

        MateoLiveActivityDismissals.entryIDs.insert(activity.attributes.entryID)
        await activity.end(nil, dismissalPolicy: .immediate)
        return .result()
    }
}
