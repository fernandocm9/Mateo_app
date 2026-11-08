// Target membership: Runner AND MateoLiveActivityExtension.
import ActivityKit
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
