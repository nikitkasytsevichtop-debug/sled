import ActivityKit
import Foundation

struct RecorderAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let start: Date
        let paused: Int?
    }
}
