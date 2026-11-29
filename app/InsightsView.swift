import AppKit
import SwiftUI
import Charts

// The Insights page, with the streak calendar.

extension SettingsView {
    private var keptFor: String {
        switch controller.retention {
        case .sixMonths: return "six months"
        case .forever: return "until you delete them"
        case .thirtyDays: return "30 days"
        }
    }

    var insightsView: some View {
        page("Insights", "Counted on this Mac from the dictations History keeps. Nothing is sent anywhere.") {
            switch controller.insights {
            case .historyOff:
                insightsNotice("History is off", "Insights counts only what History keeps on this Mac, so there is nothing to count. Turn History on in History & Privacy to see your words, pace and streaks.")
            case .empty:
                insightsNotice("Nothing to count", "History keeps dictations for \(keptFor). It has none right now: either you have not dictated yet, or older dictations have expired. Insights counts only what History still has.")
            case .stats(let stats):
                insightsStats(stats)
            }
        }
    }

    private func insightsNotice(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(WindowType.body(22, weight: .semibold))
            help(detail)
            Button("Open History & Privacy") { section = .privacy; screen = .settings }.buttonStyle(InkButtonStyle(kind: .outline))
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading).background(Palette.accent16).padding(.top, 28)
    }

    private func insightsStats(_ s: Insights.Stats) -> some View {
        let timed = "Based on \(s.timedDictations) of \(s.dictations) dictations with a recorded duration. Includes pauses."
        return VStack(alignment: .leading, spacing: 24) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                insightMetric("Words dictated", s.words.formatted(), "Words in the final transcripts still in History.")
                insightMetric("Dictations", s.dictations.formatted(), "Dictations with a nonempty final transcript.")
                insightMetric("Recording time", s.recordingSeconds.map(Insights.duration) ?? "—", timed)
                insightMetric("Speaking pace", s.wordsPerMinute.map { "\(Int($0.rounded())) WPM" } ?? "—", "Five-character words per minute. " + timed)
                insightMetric("Est. time saved", s.secondsSaved.map(Insights.duration) ?? "—", "Estimated against typing at \(Int(Insights.typingWPM.rounded())) WPM; not your measured typing speed. " + timed)
                insightMetric("Words / dictation", s.averageWords.formatted(.number.precision(.fractionLength(1))), "Average final word count per dictation.")
                insightMetric("Words changed", s.wordsChanged.formatted(), "Differences between raw and final text, including cleanup, dictionary spellings and History edits. Not an accuracy score.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), alignment: .top)], alignment: .leading, spacing: 28) {
                dailyActivity(s).frame(height: 300, alignment: .top)
                VStack(alignment: .leading, spacing: 12) {
                    insightHeading("Streak", "Calendar shows the last five weeks. A day counts after one dictation in this Mac’s time zone. Streak totals use all retained History.")
                    HStack(spacing: 24) {
                        VStack(alignment: .leading) {
                            Text("\(s.currentStreak) \(s.currentStreak == 1 ? "day" : "days")").font(WindowType.body(22, weight: .bold))
                            mono("Current", size: 11, color: Palette.ink70)
                        }
                        VStack(alignment: .leading) {
                            Text("\(s.longestStreak) \(s.longestStreak == 1 ? "day" : "days")").font(WindowType.body(22, weight: .bold))
                            mono("Longest retained", size: 11, color: Palette.ink70)
                        }
                    }
                    StreakCalendar(days: s.days, weeks: 5,
                                   cutoff: controller.retention.cutoff())
                }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 300, alignment: .top)
                hourlyActivity(s).frame(height: 300, alignment: .top)
                VStack(alignment: .leading, spacing: 12) {
                    insightHeading("Top apps", "Ranked by words in retained History. \(s.withoutApp) dictations have no destination app recorded.")
                    if s.apps.isEmpty { help("App usage appears after a destination app is recorded.") }
                    ForEach(s.apps.prefix(6), id: \.app) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(appName(item.app)).font(WindowType.body(14)).lineLimit(1)
                                Spacer()
                                Text("\(item.words.formatted()) words").font(WindowType.body(12)).foregroundStyle(Palette.ink70)
                            }
                            GeometryReader { geometry in
                                Rectangle().fill(Palette.accent).frame(width: geometry.size.width * Double(item.words) / Double(max(s.apps.first?.words ?? 1, 1)))
                            }.frame(height: 5).background(Palette.ink20)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(appName(item.app)), \(item.words) words, \(item.count) dictations")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 300, alignment: .top)
            }
            help("Based on retained History · kept for \(keptFor). Older entries may lack duration or app data.", color: Palette.ink64)
        }.padding(.top, 20)
    }

    private func insightMetric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            insightHeading(title, detail)
            Text(value).font(WindowType.body(28, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
        .overlay(alignment: .bottom) { softRule }
    }

    private func insightHeading(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 4) {
            eyebrow(title)
            SettingInfoButton(text: detail).accessibilityLabel("About " + title)
        }
    }

    private func dailyActivity(_ s: Insights.Stats) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0..<30).compactMap { calendar.date(byAdding: .day, value: $0 - 29, to: today) }
        return VStack(alignment: .leading, spacing: 12) {
            insightHeading("Daily activity", "Words per day over the last 30 days, in this Mac’s time zone. Counts include only retained History.")
            Chart(days, id: \.self) { day in
                BarMark(x: .value("Day", day, unit: .day), y: .value("Words", s.dailyWords[day, default: 0]))
                    .foregroundStyle(Palette.accent)
                    .accessibilityLabel(day.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue("\(s.dailyWords[day, default: 0]) words")
            }
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 10)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
            .frame(height: 264)
        }
    }

    private func hourlyActivity(_ s: Insights.Stats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            insightHeading("Busiest hours", "Dictations started in each hour, using this Mac’s current time zone. Includes all retained History; not recording duration.")
            Chart(0..<24, id: \.self) { hour in
                BarMark(x: .value("Hour", hour), y: .value("Dictations", s.hourlyDictations[hour]))
                    .foregroundStyle(Palette.accent)
                    .accessibilityLabel("\(hour):00–\(hour):59")
                    .accessibilityValue("\(s.hourlyDictations[hour]) dictations")
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis { AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel { if let hour = value.as(Int.self) { Text(hour == 0 ? "12am" : hour < 12 ? "\(hour)am" : hour == 12 ? "12pm" : "\(hour - 12)pm") } }
            } }
            .frame(height: 264)
        }
    }

}

/// Weeks as rows, Monday to Sunday across; days before History's cutoff are faded
/// out, since their dictations have expired.
private struct StreakCalendar: View {
    let days: Set<Date>
    let weeks: Int
    let cutoff: Date?
    var body: some View {
        var calendar = Calendar.current; calendar.firstWeekday = 2
        let today = calendar.startOfDay(for: Date())
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let first = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) ?? thisWeek
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(0..<7, id: \.self) { weekday in
                Text(calendar.shortStandaloneWeekdaySymbols[(weekday + 1) % 7])
                    .font(WindowType.body(11)).foregroundStyle(Palette.ink70)
                    .frame(maxWidth: .infinity).padding(.bottom, 4)
            }
            ForEach(0..<(weeks * 7), id: \.self) { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: first) ?? first
                let on = days.contains(day)
                Text("\(calendar.component(.day, from: day))")
                    .font(WindowType.body(11, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? Color.white : Palette.ink70)
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .background(on ? Palette.accent : Palette.ink.opacity(0.06), in: Capsule())
                    .overlay(Capsule().strokeBorder(day == today ? Palette.ink : Color.clear, lineWidth: 1.5))
                    .opacity(day > today || cutoff.map { day < calendar.startOfDay(for: $0) } == true ? 0.3 : 1)
                    .help(day.formatted(date: .abbreviated, time: .omitted) + (on ? ": dictated" : ": no retained dictation"))
            }
        }
        .accessibilityElement().accessibilityLabel("Dictation days")
        .accessibilityValue("\(days.filter { $0 >= first && $0 <= today }.count) days with dictation in the last \(weeks) weeks")
    }
}
