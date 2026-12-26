import ActivityKit
import Foundation

struct RecorderAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        let start: Date
        let paused: Int?
    }
}
