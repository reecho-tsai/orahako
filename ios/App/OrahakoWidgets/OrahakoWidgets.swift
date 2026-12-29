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
        OrahakoWidgetEntry(date: .now, title: kind == "exam" ? "考试安排" : "今日课程", detail: "打开酸橙盒查看详情", accent: .blue)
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
        let title = snapshot["title"] as? String ?? (kind == "exam" ? "考试安排" : "今日课程")
        let detail: String
        if let courses = snapshot["courses"] as? [[String: Any]], let first = courses.first {
            detail = [first["title"] as? String, first["location"] as? String].compactMap { $0 }.joined(separator: " · ")
        } else if let text = snapshot["detail"] as? String {
            detail = text
        } else {
            detail = "打开酸橙盒查看详情"
        }
        return OrahakoWidgetEntry(date: .now, title: title, detail: detail, accent: kind == "exam" ? .orange : .blue)
    }
}

struct OrahakoWidgetView: View {
    let entry: OrahakoWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.title).font(.headline).foregroundStyle(entry.accent)
            Text(entry.detail).font(.subheadline).lineLimit(3)
            Spacer(minLength: 0)
            Text(entry.date, style: .time).font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .containerBackground(.fill.tertiary, for: .widget)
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
