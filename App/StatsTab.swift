import SwiftUI
import Charts
#if canImport(GooglyShared)
import GooglyShared
#endif

/// Statistics: today, the streak and the last seven days. Encouraging, never guilt-tripping.
struct StatsTab: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var ui: WorkspaceUI
    var info: HeaderInfo

    var body: some View {
        let stats = model.stats
        VStack(spacing: 0) {
            TabHeader(ui: ui, model: model, tab: .stats, connectionName: info.connectionName, onSettings: info.onSettings) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    cheer(stats)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        tile("Fokus heute", "\(Int(stats.todayFocusMinutes.rounded())) min", icon: "flame", color: Theme.red)
                        tile("Pomodoros heute", "\(stats.todayPomodoros)", icon: "timer", color: Theme.peach)
                        tile("Aufgaben erledigt", "\(stats.todayTodosDone)", icon: "checkmark.circle", color: Theme.green)
                        tile("Serie", "\(stats.streakDays) \(stats.streakDays == 1 ? "Tag" : "Tage")", icon: "bolt", color: Theme.yellow)
                        tile(stats.overdueTodos > 0 ? "Offene Aufgaben, \(stats.overdueTodos) überfällig" : "Offene Aufgaben", "\(stats.openTodos)", icon: "tray", color: Theme.accentLight)
                        if let share = stats.onTaskShare {
                            tile("Bei der Sache (7 Tage)", "\(Int((share * 100).rounded())) %", icon: "eye", color: Theme.accentLight)
                        } else {
                            tile("Chats", "\(stats.chats)", icon: "text.bubble", color: Theme.accentLight)
                        }
                    }
                    week(stats)
                    totals(stats)
                }
                .padding(16)
                .workspaceColumn()
            }
        }
        .background(Theme.background)
    }

    private func cheer(_ stats: WorkspaceStats) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.headline(stats)).font(.heading(20)).foregroundStyle(Theme.text)
                Text("Diese Woche: \(Int(stats.weekFocusMinutes.rounded())) Minuten Fokus, \(stats.weekTodosDone) Aufgaben erledigt.")
                    .font(.ui(13)).foregroundStyle(Theme.soft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    static func headline(_ stats: WorkspaceStats) -> String {
        if stats.todayFocusMinutes >= 90 { return "Was für ein Tag. Gönn dir eine Pause!" }
        if stats.todayFocusMinutes > 0 || stats.todayTodosDone > 0 { return "Läuft bei dir!" }
        if stats.streakDays > 0 { return "Deine Serie wartet: eine kleine Runde reicht." }
        return "Jeder Anfang zählt. Fang klein an."
    }

    private func tile(_ title: String, _ value: String, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.ui(12)).foregroundStyle(Theme.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func week(_ stats: WorkspaceStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Fokus-Minuten, letzte 7 Tage")
            chart(stats.days, color: Theme.accent) { $0.focusMinutes }.frame(height: 170)
            SectionLabel("Erledigte Aufgaben").padding(.top, 8)
            chart(stats.days, color: Theme.green) { Double($0.todosDone) }.frame(height: 90)
        }
        .card()
    }

    /// Minutes and todos each get their own chart: they don't share a scale.
    private func chart(_ days: [WorkspaceStats.Day], color: Color, value: @escaping (WorkspaceStats.Day) -> Double) -> some View {
        Chart(days) { day in
            BarMark(x: .value("Tag", day.date, unit: .day), y: .value("Wert", value(day)), width: .ratio(0.55))
                .foregroundStyle(color)
                .cornerRadius(4)
                .annotation(position: .top, spacing: 3) {
                    if value(day) > 0 {
                        Text("\(Int(value(day).rounded()))").font(.ui(11)).monospacedDigit().foregroundStyle(Theme.soft)
                    }
                }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.abbreviated).locale(Locale(identifier: "de_DE")), centered: true)
                    .foregroundStyle(Theme.soft)
            }
        }
        // The bars carry their values, so the axis stays empty; at least 1 keeps an all-zero week flat.
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...max(1, (days.map(value).max() ?? 0) * 1.2))
    }

    private func totals(_ stats: WorkspaceStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Insgesamt")
            row("Pomodoros", "\(stats.totalPomodoros)")
            row("Keramik-Fokus-Sessions (7 Tage)", "\(stats.focusSessions)")
            row("Notizen", "\(stats.notes)")
            row("Chats", "\(stats.chats)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.ui(14)).foregroundStyle(Theme.soft)
            Spacer()
            Text(value).font(.code(14)).foregroundStyle(Theme.text)
        }
    }
}
