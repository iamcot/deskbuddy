import Foundation

/// Keep dates, owners and deadlines attached to the actual MCP rows.
struct MeetingReview {
    private var schedules = [String]()
    private var actions = [String]()
    var complete: Bool { !schedules.isEmpty && !actions.isEmpty }

    static func weeks(_ now: Date = Date(), zone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = zone
        guard let monday = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return "" }
        func day(_ offset: Int) -> String {
            TeamsParse.isoDay(cal.date(byAdding: .day, value: offset, to: monday) ?? monday, tz: zone)
        }
        let past = cal.isDateInWeekend(now) ? 0 : -7
        return "Next week = \(day(7)) to \(day(13)). Most recent working week = \(day(past)) to \(day(past + 6))."
    }

    mutating func add(_ name: String, args: [String:Any], text: String) {
        let json = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        let from = args["from"] as? String
        let to = args["to"] as? String
        func clean(_ s: String) -> String {
            s.components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "*", with: "\\*")
                .replacingOccurrences(of: "`", with: "\\`")
        }
        func valid(_ day: String) -> Bool {
            day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil &&
                day >= (from ?? day) && day <= (to ?? day)
        }
        switch name {
        case "list_teams_calendar", "get_saved_calendar":
            guard let result = json as? [String:Any], let start = result["from"] as? String,
                  let end = result["to"] as? String, valid(start), valid(end), start <= end,
                  let rows = result["events"] as? [[String:Any]] else {
                schedules.append("Không xác minh được khoảng ngày của lịch.")
                return
            }
            let source = name == "list_teams_calendar" ? "Teams" : "đã lưu · " + clean(result["saved_at"] as? String ?? "chưa rõ lúc lưu")
            var lines = ["**Lịch \(source) · \(start) → \(end)**"]
            var partial = result["partial"] as? Bool == true
            for row in rows {
                guard let date = row["date_iso"] as? String, valid(date), date >= start, date <= end,
                      let title = row["title"] as? String, let time = row["start"] as? String else {
                    partial = true
                    continue
                }
                let status = (row["status"] as? String).map { " · " + clean($0) } ?? ""
                lines.append("- \(date) \(clean(time)) · \(clean(title))\(status)")
            }
            if rows.isEmpty { lines.append("Chưa tìm thấy sự kiện trong nguồn này.") }
            if partial { lines.append("Lịch có thể thiếu, đã bỏ qua bản ghi không xác minh được ngày giờ.") }
            schedules.append(lines.joined(separator: "\n"))
        case "get_meeting_actions":
            guard let rows = json as? [[String:Any]] else {
                actions.append("Chưa xác minh được đầu việc từ biên bản.")
                return
            }
            let scope = args["mine_only"] as? Bool == true ? " của bạn" : ""
            var lines = ["**Đầu việc đang mở\(scope) · ngày họp \(clean(from ?? "…")) → \(clean(to ?? "…"))**"]
            for row in rows {
                guard let day = row["meeting_date"] as? String, valid(day),
                      let task = row["task"] as? String else {
                    lines.append("Bỏ qua đầu việc chưa xác minh được ngày họp.")
                    continue
                }
                let owner = row["owner"] as? String ?? ""
                let due = row["due_text"] as? String ?? ""
                let who = row["is_mine"] as? Bool == true ? "Bạn" : (owner.isEmpty ? "Chưa rõ người phụ trách" : clean(owner))
                let deadline = due.isEmpty ? "" : " · hạn " + clean(due)
                lines.append("- \(day) · \(who) · \(clean(task))\(deadline)")
            }
            if rows.isEmpty { lines.append("Chưa tìm thấy đầu việc đang mở trong biên bản đã lưu.") }
            actions.append(lines.joined(separator: "\n"))
        default: break
        }
    }

    var report: String {
        let calendar = schedules.isEmpty ? ["Chưa xác minh được lịch họp."] : schedules
        let items = actions.isEmpty ? ["Chưa xác minh được đầu việc từ biên bản."] : actions
        return (calendar + items).joined(separator: "\n\n")
    }
}
