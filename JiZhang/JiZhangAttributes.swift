import ActivityKit
import Foundation

/// 主 App 与 Widget Extension 共享的灵动岛数据结构
struct JiZhangAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var detail: String
        var isWarning: Bool
    }
}
