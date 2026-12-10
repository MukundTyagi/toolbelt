import os

enum Log {
    static let app = Logger(subsystem: "com.mukund.toolbelt", category: "app")
    static let wheel = Logger(subsystem: "com.mukund.toolbelt", category: "wheel")
    static let hit = Logger(subsystem: "com.mukund.toolbelt", category: "hit")
    static let action = Logger(subsystem: "com.mukund.toolbelt", category: "action")
}
