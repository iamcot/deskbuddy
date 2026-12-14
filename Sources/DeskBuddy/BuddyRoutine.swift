import Foundation
import CryptoKit

enum BuddyRoutine: String, CaseIterable {
    case prep, review, brief, follow

    var title: String {
        switch self {
        case .prep: "Chuẩn bị trước họp 15 phút"
        case .review: "Tóm tắt và đề xuất việc sau họp"
        case .brief: "Tổng hợp đầu ngày"
        case .follow: "Việc chờ phản hồi lúc 15 giờ"
        }
    }

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "deskbuddy.routine." + rawValue) as? Bool ?? (self == .review || self == .brief) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "deskbuddy.routine." + rawValue) }
    }

    static func upcoming(_ events: [SavedCalendarEvent], now: Date) -> [SavedCalendarEvent] {
        events.filter { event in
            guard let start = event.startAt, start > now, start.timeIntervalSince(now) <= 900 else { return false }
            return !TeamsParse.isSkippableEvent(title: event.title, status: event.status, flags: event.flags)
        }
    }

    static func key(_ event: SavedCalendarEvent) -> String {
        Data(SHA256.hash(data: Data(event.key.utf8))).base64EncodedString()
    }
}
