import SwiftUI
import WidgetKit

private let appGroup = "group.me.uwen.orahako"

struct OrahakoWidgetEntry: TimelineEntry {
    let date: Date
    let title: String
    let detail: String
    let accent: Color
}

struct OrahakoWidgetProvider: TimelineProvider {
    let kind: String

    func placeholder(in context: Context) -> OrahakoWidgetEntry {
        OrahakoWidgetEntry(date: .now, title: title, detail: detailFallback, accent: accent)
    }

    func getSnapshot(in context: Context, completion: @escaping (OrahakoWidgetEntry) -> Void) {
        completion(readEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OrahakoWidgetEntry>) -> Void) {
        let entry = readEntry()
        let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now.addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }

    private func readEntry() -> OrahakoWidgetEntry {
        let defaults = UserDefaults(suiteName: appGroup)
        let snapshot = defaults?.dictionary(forKey: "widget.snapshot.\(kind)") ?? [:]
        let title = snapshot["title"] as? String ?? self.title
        return OrahakoWidgetEntry(date: .now, title: title, detail: detail(from: snapshot), accent: accent)
    }

    private var title: String {
        switch kind {
        case "exam": return "考试安排"
        case "exam-compact": return "近期考试"
        case "tomorrow": return "明日课程"
        default: return "今日课程"
        }
    }

    private var detailFallback: String {
        kind.hasPrefix("exam") ? "打开酸橙盒查看考试" : "打开酸橙盒查看课程"
    }

    private var accent: Color {
        if kind.hasPrefix("exam") { return .orange }
        return kind == "tomorrow" ? .purple : .blue
    }

    private func detail(from snapshot: [String: Any]) -> String {
        if kind.hasPrefix("exam"),
           let exams = snapshot["exams"] as? [[String: Any]],
           let first = exams.first {
            return [
                first["exam_name"] as? String ?? first["name"] as? String,
                first["time_text"] as? String,
                first["exam_location"] as? String,
            ].compactMap { $0 }.joined(separator: " · ")
        }

        if let courses = snapshot["courses"] as? [[String: Any]],
           let course = selectedCourse(from: courses, snapshot: snapshot) {
            return [
                course["name"] as? String ?? course["title"] as? String,
                course["classroom"] as? String ?? course["location"] as? String,
            ].compactMap { $0 }.joined(separator: " · ")
        }

        return snapshot["detail"] as? String ?? detailFallback
    }

    private func selectedCourse(from courses: [[String: Any]], snapshot: [String: Any]) -> [String: Any]? {
        guard kind == "schedule" || kind == "tomorrow",
              let week = snapshot["week"] as? [String: Any],
              let weekday = week["weekday"] as? Int,
              let currentWeek = week["week"] as? Int else {
            return courses.first
        }

        let targetWeekday = kind == "tomorrow" ? (weekday == 7 ? 1 : weekday + 1) : weekday
        let targetWeek = kind == "tomorrow" && weekday == 7 ? currentWeek + 1 : currentWeek
        return courses.first {
            guard ($0["week_day"] as? Int) == targetWeekday else { return false }
            guard let weeks = $0["week_list"] as? [Int], !weeks.isEmpty else { return true }
            return weeks.contains(targetWeek)
        } ?? courses.first
    }
}

struct OrahakoWidgetView: View {
    let entry: OrahakoWidgetEntry

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 8) {
            Text(entry.title).font(.headline).foregroundStyle(entry.accent)
            Text(entry.detail).font(.subheadline).lineLimit(3)
            Spacer(minLength: 0)
            Text(entry.date, style: .time).font(.caption2).foregroundStyle(.secondary)
        }
        .padding()

        if #available(iOSApplicationExtension 17.0, *) {
            content.containerBackground(.fill.tertiary, for: .widget)
        } else {
            content.background(Color(.systemBackground))
        }
    }
}

struct OrahakoScheduleWidget: Widget {
    let kind = "schedule"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OrahakoWidgetProvider(kind: kind)) { entry in OrahakoWidgetView(entry: entry) }
            .configurationDisplayName("课程安排")
            .description("查看今日课程安排")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OrahakoExamWidget: Widget {
    let kind = "exam"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OrahakoWidgetProvider(kind: kind)) { entry in OrahakoWidgetView(entry: entry) }
            .configurationDisplayName("考试安排")
            .description("查看近期考试安排")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OrahakoTomorrowWidget: Widget {
    let kind = "tomorrow"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OrahakoWidgetProvider(kind: kind)) { entry in OrahakoWidgetView(entry: entry) }
            .configurationDisplayName("明日课程")
            .description("查看明日课程安排")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OrahakoExamCompactWidget: Widget {
    let kind = "exam-compact"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OrahakoWidgetProvider(kind: kind)) { entry in OrahakoWidgetView(entry: entry) }
            .configurationDisplayName("近期考试")
            .description("查看近期考试安排")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
