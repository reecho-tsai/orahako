import SwiftUI
import WidgetKit

@main
struct OrahakoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        OrahakoScheduleWidget()
        OrahakoTomorrowWidget()
        OrahakoExamWidget()
        OrahakoExamCompactWidget()
    }
}
